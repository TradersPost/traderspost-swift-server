import AsyncHTTPClient
import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import NIOCore
import TradersPost
import XCTest

@testable import App

private let here = "http://server.test"
private let clientAddress = "com.example.app://signed-in"
private let verifier = String(repeating: "v", count: 43)
private let account: JSONValue = [
    "id": "00000000-0000-4000-b000-000000000001", "name": "Test account", "status": "paid",
    "timezone": "America/New_York", "is_active": true,
]

final class GateTests: XCTestCase {
    func testTheClientGetsATokenOfThisServerAndNeverOneOfTradersPost() async throws {
        try await withServer { client, fake in
            let back = try await client.comeBack(["code": "tp-code"])
            XCTAssertTrue(back.location.hasPrefix("\(clientAddress)?"))
            XCTAssertEqual(back.query["state"], "mine")
            XCTAssertEqual(back.query["iss"], here)
            let answer = try await client.take(back.query["code"])
            XCTAssertFalse(answer.text.contains("access-1") || answer.text.contains("refresh"))

            let token = try XCTUnwrap(answer.field("access_token"))
            let passed = try await client.send("/v1/account", token: token)
            XCTAssertEqual(passed.json, account)
            let hello = try await client.send("/hello", token: token)
            XCTAssertEqual(hello.json, ["hello": "Test account"])
            let calls = await fake.to("/v1/account")
            XCTAssertEqual(Set(calls.map { $0.headers[.authorization] }), ["Bearer access-1"])
        }
    }

    func testASignInOnlyGoesBackToTheClient() async throws {
        try await withServer { client, _ in
            let others = [
                "https://evil.test/", "com.example.app://other", "http://localhost.evil.test/", "http://localhost/x",
                "",
            ]
            for address in others {
                let answer = try await client.ask(address)
                XCTAssertEqual(answer.status, 400, address)
            }
            let answer = try await client.ask("http://localhost:8081")
            XCTAssertEqual(answer.status, 302)
        }
    }

    func testItNeverAsksForRealMoney() async throws {
        try await withServer { client, _ in
            let asked = try await client.ask(scope: "read:account write:trading:live write:trading:paper")
            XCTAssertEqual(asked.query["scope"], "read:account write:trading:paper")
        }
    }

    func testACodeWorksOnceAndOnlyForWhoAsked() async throws {
        try await withServer { client, _ in
            var code = try await client.comeBack(["code": "tp-code"]).query["code"]
            let other = try await client.take(code, verifier: String(repeating: "w", count: 43))
            XCTAssertEqual(other.json, ["error": "invalid_grant"])
            code = try await client.comeBack(["code": "tp-code"]).query["code"]
            let first = try await client.take(code)
            XCTAssertEqual(first.status, 200)
            let second = try await client.take(code)
            XCTAssertEqual(second.status, 400)
        }
    }

    func testThePersonCanSayNo() async throws {
        try await withServer { client, _ in
            let back = try await client.comeBack(["error": "access_denied"])
            XCTAssertEqual(back.query["error"], "access_denied")
            let invented = try await client.send("/oauth/back?state=invented&code=x")
            XCTAssertEqual(invented.status, 400)
        }
    }

    func testASignInWithoutAnAnswerGoesBackToTheClient() async throws {
        try await withServer { client, fake in
            let asked = try await client.ask()
            await fake.set(answers: false)
            let back = try await client.comeBack(["code": "tp-code"], to: asked)
            XCTAssertTrue(back.location.hasPrefix("\(clientAddress)?"))
            XCTAssertEqual(back.query["error"], "server_error")
            XCTAssertNil(back.query["code"])
        }
    }

    func testOnlyAllowedCallsArePassedOn() async throws {
        try await withServer { client, fake in
            let without = try await client.send("/v1/account")
            XCTAssertEqual(without.status, 401)
            let invented = try await client.send("/hello", token: "invented")
            XCTAssertEqual(invented.status, 401)
            let token = try await client.signIn()
            let target = "/v1/connection-accounts/abc/positions/BTC%2FUSD?cursor=a%2Fb&limit=5"
            let passed = try await client.send(target, token: token)
            XCTAssertEqual(passed.json, ["target": .string(target)])
            let before = await fake.calls.count
            let refused: [(HTTPRequest.Method, String)] = [
                (.post, "/v1/connection-accounts/abc/orders"), (.delete, "/v1/strategies/abc"),
                (.get, "/v1/%2e%2e/oauth/token"), (.get, "/v1//evil"),
            ]
            for (method, path) in refused {
                let answer = try await client.send(path, method: method, token: token)
                XCTAssertEqual(answer.status, 403, path)
            }
            let after = await fake.calls.count
            XCTAssertEqual(after, before)
        }
    }

    /// The connection is used before, and closed when the next call has arrived: some HTTP clients then send it again.
    func testACallIsSentOnceEvenWithoutAnAnswer() async throws {
        try await withServer(allowed: Gate.allowed + [Allowed(.post, "/v1/orders")]) { client, fake in
            let token = try await client.signIn()
            for method in [HTTPRequest.Method.post, .get] {
                await fake.set(answers: true)
                _ = try await client.send("/v1/account", token: token)
                await fake.set(answers: false)
                let answer = try await client.send(
                    "/v1/orders", method: method, token: token, more: [.idempotencyKey: "one"],
                    body: method == .post ? #"{"symbol":"AAPL"}"# : "")
                XCTAssertEqual(answer.status, 504)
                XCTAssertEqual(answer.field("code"), "no_answer")
            }
            let sent = await fake.to("/v1/orders")
            XCTAssertEqual(sent.map(\.method), [.post, .get])
            XCTAssertEqual(sent.first?.headers[.idempotencyKey], "one")
            XCTAssertEqual(sent.first?.body, #"{"symbol":"AAPL"}"#)
        }
    }

    func testCallsThatComeTogetherShareOneRenewal() async throws {
        try await withServer { client, fake in
            await fake.set(lasts: 30)
            let token = try await client.signIn()
            await fake.set(lasts: 3600)
            let answers = try await withThrowingTaskGroup(of: Int.self) { group in
                for _ in 0..<5 { group.addTask { try await client.send("/v1/account", token: token).status } }
                return try await group.reduce(into: []) { $0.append($1) }
            }
            XCTAssertEqual(answers, [200, 200, 200, 200, 200])
            let renewals = await fake.to("/oauth/token")
            XCTAssertEqual(renewals.count, 2)
            let calls = await fake.to("/v1/account")
            XCTAssertEqual(Set(calls.map { $0.headers[.authorization] }), ["Bearer access-2"])
        }
    }

    func testARefreshTokenIsNeverSentTwice() async throws {
        try await withServer { client, fake in
            await fake.set(lasts: 30)
            let token = try await client.signIn()
            await fake.set(answers: false)
            let first = try await client.send("/v1/account", token: token)
            XCTAssertEqual(first.status, 504)
            await fake.set(answers: true)
            for path in ["/v1/account", "/hello"] {
                let answer = try await client.send(path, token: token)
                XCTAssertEqual(answer.status, 401, path)
            }
            let sent = await fake.to("/oauth/token")
            XCTAssertEqual(sent.count, 2)
        }
    }

    func testARefusedRenewalEndsTheSignIn() async throws {
        for path in ["/hello", "/v1/account"] {
            try await withServer { client, fake in
                await fake.set(lasts: 30)
                let token = try await client.signIn()
                await fake.forgetRefreshTokens()
                let answer = try await client.send(path, token: token)
                XCTAssertEqual(answer.status, 401, path)
            }
        }
    }

    func testARenewalThatHasToWaitIsTriedAgain() async throws {
        try await withServer { client, fake in
            await fake.set(lasts: 30)
            let token = try await client.signIn()
            await fake.set(busy: true)
            let first = try await client.send("/hello", token: token)
            XCTAssertEqual(first.status, 502)
            await fake.set(busy: false)
            let second = try await client.send("/hello", token: token)
            XCTAssertEqual(second.status, 200)
        }
    }

    func testSigningOutEndsItAtTradersPostToo() async throws {
        try await withServer { client, fake in
            let token = try await client.signIn()
            _ = try await client.post("/oauth/revoke", ["token": token])
            let sent = await fake.to("/oauth/revoke")
            XCTAssertEqual(sent.first?.body.contains("refresh-1"), true)
            let answer = try await client.send("/v1/account", token: token)
            XCTAssertEqual(answer.status, 401)
        }
    }

    func testWhatTradersPostRefusesIsRefusedHereToo() async throws {
        try await withServer { client, fake in
            let token = try await client.signIn()
            await fake.set(ended: true)
            for path in ["/hello", "/v1/account"] {
                let answer = try await client.send(path, token: token)
                XCTAssertEqual(answer.status, 401, path)
                XCTAssertEqual(answer.headers[.contentType], "application/problem+json", path)
            }
        }
    }

    func testItRegistersAgainBeforeTradersPostForgetsIt() async throws {
        for (seconds, count) in [(Gate.registeredSeconds, 1), (-1, 2)] {
            try await withServer(registeredSeconds: seconds) { client, fake in
                _ = try await client.signIn()
                _ = try await client.signIn()
                let sent = await fake.to("/oauth/register")
                XCTAssertEqual(sent.count, count)
            }
        }
    }
}

/// Runs the server against a fake TradersPost on a port of this computer.
private func withServer(
    allowed: [Allowed] = Gate.allowed, registeredSeconds: Int = Gate.registeredSeconds,
    _ test: @escaping @Sendable (Client, FakeTradersPost) async throws -> Void
) async throws {
    let fake = FakeTradersPost()
    var application = Application(router: fake.router())
    application.logger.logLevel = .critical
    let http = makeHTTPClient()
    do {
        try await application.test(.live) { live in
            let api = "http://localhost:\(try XCTUnwrap(live.port))"
            await fake.set(address: api)
            let router = makeRouter(
                api: try XCTUnwrap(URL(string: api)), address: here,
                clientAddresses: [clientAddress, "http://localhost/"], http: http, allowed: allowed,
                registeredSeconds: registeredSeconds)
            try await Application(router: router).test(.router) { server in
                try await test(Client(server: server, api: api), fake)
            }
        }
    } catch {
        try await http.shutdown()
        throw error
    }
    try await http.shutdown()
}

private struct Answer {
    let status: Int
    let headers: HTTPFields
    let text: String

    var json: JSONValue { (try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))) ?? .null }
    func field(_ name: String) -> String? {
        guard case .dictionary(let fields) = json, case .string(let value)? = fields[name] else { return nil }
        return value
    }
    var location: String { headers[.location] ?? "" }
    var query: [String: String] {
        let items = URLComponents(string: location)?.queryItems ?? []
        return Dictionary(items.map { ($0.name, $0.value ?? "") }) { first, _ in first }
    }
}

/// The client of this app.
private struct Client: Sendable {
    let server: any TestClientProtocol
    let api: String

    func send(
        _ target: String, method: HTTPRequest.Method = .get, token: String? = nil, more: HTTPFields = [:],
        body: String = ""
    ) async throws -> Answer {
        var headers = more
        headers[.authorization] = token.map { "Bearer \($0)" }

        return try await server.execute(
            uri: target, method: method, headers: headers, body: ByteBuffer(string: body)
        ) { Answer(status: $0.status.code, headers: $0.headers, text: String(buffer: $0.body)) }
    }

    func post(_ path: String, _ form: [String: String]) async throws -> Answer {
        try await send(path, method: .post, body: encode(form))
    }

    func ask(_ address: String = clientAddress, scope: String = "read:account") async throws -> Answer {
        let asked = [
            "redirect_uri": address, "state": "mine", "scope": scope, "code_challenge_method": "S256",
            "code_challenge": OAuth.codeChallenge(verifier),
        ]
        return try await send("/oauth/authorize?\(encode(asked))")
    }

    func comeBack(_ answer: [String: String], to asked: Answer? = nil) async throws -> Answer {
        var answer = answer
        if let asked {
            answer["state"] = asked.query["state"]
        } else {
            answer["state"] = try await ask().query["state"]
        }
        answer["iss"] = api

        return try await send("/oauth/back?\(encode(answer))")
    }

    func take(_ code: String?, verifier: String = verifier) async throws -> Answer {
        try await post(
            "/oauth/token", ["code": code ?? "", "redirect_uri": clientAddress, "code_verifier": verifier])
    }

    func signIn() async throws -> String {
        let code = try await comeBack(["code": "tp-code"]).query["code"]
        let answer = try await take(code)
        return try XCTUnwrap(answer.field("access_token"))
    }

    private func encode(_ fields: [String: String]) -> String {
        var parts = URLComponents()
        parts.queryItems = fields.map { URLQueryItem(name: $0, value: $1) }
        return parts.percentEncodedQuery ?? ""
    }
}

/// Answers as TradersPost does. Each sign-in and each renewal gives new tokens, and a refresh token works once.
private actor FakeTradersPost {
    struct Call {
        let method: HTTPRequest.Method
        let target: String
        let headers: HTTPFields
        let body: String
        var path: Substring { target.prefix { $0 != "?" } }
    }

    private(set) var calls: [Call] = []
    private var address = ""
    private var count = 0
    private var refreshTokens: Set<String> = []
    private var lasts = 3600
    private var answers = true
    private var busy = false
    private var ended = false

    func set(
        address: String? = nil, lasts: Int? = nil, answers: Bool? = nil, busy: Bool? = nil, ended: Bool? = nil
    ) {
        self.address = address ?? self.address
        self.lasts = lasts ?? self.lasts
        self.answers = answers ?? self.answers
        self.busy = busy ?? self.busy
        self.ended = ended ?? self.ended
    }

    func forgetRefreshTokens() { refreshTokens = [] }

    func to(_ path: String) -> [Call] { calls.filter { $0.path == path } }

    nonisolated func router() -> Router<Context> {
        let router = Router(context: Context.self)
        for method in [HTTPRequest.Method.get, .post] {
            router.on("/**", method: method) { request, context in
                let body = String(buffer: try await request.body.collect(upTo: context.maxUploadSize))
                let call = Call(
                    method: request.method, target: request.head.path ?? "", headers: request.headers, body: body)
                guard let (status, answer) = await self.answer(call) else {
                    try await context.channel.close()
                    return Response(status: .ok)
                }
                let type = status == 401 ? "application/problem+json" : "application/json"

                return Response(
                    status: .init(code: status), headers: [.contentType: type],
                    body: .init(byteBuffer: ByteBuffer(bytes: try JSONEncoder().encode(answer))))
            }
        }

        return router
    }

    /// Nil when there is no answer.
    private func answer(_ call: Call) -> (Int, JSONValue)? {
        calls.append(call)
        switch call.path {
        case "/.well-known/oauth-authorization-server":
            return (
                200,
                [
                    "issuer": .string(address), "authorization_endpoint": "\(address)/oauth/authorize",
                    "token_endpoint": "\(address)/oauth/token", "registration_endpoint": "\(address)/oauth/register",
                    "revocation_endpoint": "\(address)/oauth/revoke",
                ]
            )
        case "/oauth/register": return (201, ["client_id": "tp-app"])
        case "/oauth/revoke": return (200, [:])
        case _ where !answers: return nil
        case "/oauth/token": return tokens(call)
        case _ where ended:
            return (
                401,
                [
                    "type": "about:blank", "title": "Unauthorized", "status": 401, "code": "unauthorized",
                    "detail": "Over.",
                ]
            )
        case "/v1/account": return (200, account)
        default: return (200, ["target": .string(call.target)])
        }
    }

    private func tokens(_ call: Call) -> (Int, JSONValue) {
        if busy { return (429, ["error": "temporarily_unavailable"]) }
        if call.body.contains("grant_type=refresh_token") {
            guard let used = refreshTokens.first(where: { call.body.contains("refresh_token=\($0)") }) else {
                return (400, ["error": "invalid_grant"])
            }
            refreshTokens.remove(used)
        }
        count += 1
        refreshTokens.insert("refresh-\(count)")

        return (
            200,
            [
                "access_token": "access-\(count)", "refresh_token": "refresh-\(count)", "expires_in": .int(lasts),
                "scope": "read:account",
            ]
        )
    }

    struct Context: RequestContext {
        var coreContext: CoreRequestContextStorage
        let channel: any Channel

        init(source: ApplicationRequestContextSource) {
            coreContext = .init(source: source)
            channel = source.channel
        }
    }
}

extension HTTPField.Name {
    fileprivate static let idempotencyKey = HTTPField.Name("idempotency-key")!
}
