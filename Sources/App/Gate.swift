import AsyncHTTPClient
import Foundation
import HTTPTypes
import Hummingbird
import TradersPost

/// A call that the client may make. The path is a regular expression for the whole path, as it is written in the request.
struct Allowed: Sendable {
    let method: HTTPRequest.Method
    let path: String

    init(_ method: HTTPRequest.Method, _ path: String) {
        self.method = method
        self.path = path
    }

    func fits(_ method: HTTPRequest.Method, _ path: String) -> Bool {
        method == self.method && path.range(of: #"\A(?:\#(self.path))\z"#, options: .regularExpression) != nil
    }
}

/// An answer that says no, as TradersPost writes it.
struct Refused: Error, HTTPResponseError {
    let status: HTTPResponse.Status
    let code: String
    let detail: String

    init(_ status: Int, _ code: String, _ detail: String) {
        self.status = .init(code: status)
        self.code = code
        self.detail = detail
    }

    static let ended = Refused(401, "unauthorized", "The sign-in has ended. Sign in again.")

    func response(from _: Request, context _: some RequestContext) throws -> Response {
        try json(
            [
                "type": "about:blank", "title": .string(detail), "status": .int(status.code), "code": .string(code),
                "detail": .string(detail),
            ],
            status: status,
            type: "application/problem+json"
        )
    }
}

/// Stands between the client of this app and TradersPost.
///
/// To the client it looks like TradersPost: the same sign-in and the same calls, so the client only needs this address in
/// place of the real one. But the tokens of TradersPost stay here. The client gets a token of this server, which opens
/// nothing else. It is sent in a header and never in a cookie, so no other page can use it and there is nothing to forge.
///
/// `address` is that of this server, and `clientAddresses` are the only ones a sign-in goes back to: a scheme of the app or
/// a page.
///
/// Everything is kept in memory: after a restart people sign in again. To keep it, use a store that encrypts it, and one
/// lock for all processes.
actor Gate {
    /// What the client may call: it can read everything, and open the live stream. Anything else is refused, orders too.
    /// Add what your app needs, one line each, such as `Allowed(.post, "/v1/connection-accounts/[^/]+/orders")`.
    static let allowed = [
        Allowed(.get, "/v1(/[A-Za-z0-9%][A-Za-z0-9._~:=!%-]*)+"),
        Allowed(.post, "/v1/streaming/sessions"),
    ]
    /// What the client may ask for. Trading with real money is not in it.
    static let scopes: [Scope] = [.readAccount, .readTrading, .writeTradingPaper, .streamMarket, .streamTrading]

    static let sentOn = ["accept", "content-type", "idempotency-key"].compactMap { HTTPField.Name($0) }
    static let sentBack = ["content-type", "retry-after", "x-request-id"].compactMap { HTTPField.Name($0) }
    static let signInSeconds = 600
    static let sessionSeconds = 30 * 24 * 3600
    /// TradersPost deletes an app that nobody signed in to for 30 days.
    static let registeredSeconds = 29 * 24 * 3600

    /// This server, as an app that TradersPost knows. Tokens are only renewed by the app they were given to.
    private final class Registered {
        let oauth: OAuth
        let issuer: String
        var ends: ContinuousClock.Instant

        init(oauth: OAuth, issuer: String, ends: ContinuousClock.Instant) {
            self.oauth = oauth
            self.issuer = issuer
            self.ends = ends
        }
    }

    /// What is kept while the person is at TradersPost: what the client asked, and what this server asked for it.
    private struct SignIn {
        let clientAddress: String
        let clientState: String
        let clientChallenge: String
        let traderspost: Registered
        let ours: AuthorizationRequest
        var tokens: TokenSet?
        let ends = ContinuousClock.now + .seconds(signInSeconds)
    }

    private let api: URL
    private let address: String
    private let name: String
    private let clientAddresses: [String]
    private let allowed: [Allowed]
    private let registeredSeconds: Int
    private let http: HTTPClient
    private var signIns: [String: SignIn] = [:]
    private var sessions: [String: Session] = [:]
    private var registered: Registered?

    init(
        api: URL, address: String, name: String, clientAddresses: [String], http: HTTPClient, allowed: [Allowed],
        registeredSeconds: Int
    ) {
        self.api = api
        self.address = address
        self.name = name
        self.clientAddresses = clientAddresses.map(withoutPort)
        self.http = http
        self.allowed = allowed
        self.registeredSeconds = registeredSeconds
    }

    nonisolated func addRoutes(to router: Router<some RequestContext>) {
        router.get("/.well-known/oauth-authorization-server") { _, _ in try await self.about() }
        router.post("/oauth/register") { _, _ in try await self.register() }
        router.get("/oauth/authorize") { request, _ in try await self.authorize(request) }
        router.get("/oauth/back") { request, _ in try await self.back(request) }
        router.post("/oauth/token") { request, context in
            try await self.token(form(request, upTo: context.maxUploadSize))
        }
        router.post("/oauth/revoke") { request, context in
            try await self.revoke(form(request, upTo: context.maxUploadSize))
        }
        for method in [HTTPRequest.Method.get, .post, .put, .patch, .delete] {
            router.on("/v1/**", method: method) { request, context in
                try await self.passOn(request, upTo: context.maxUploadSize)
            }
        }
    }

    // MARK: For your own calls

    /// The SDK for the person who sent the request. Throws a 401 when nobody is signed in, or when the sign-in has ended.
    func traderspost(_ request: Request) async throws -> TradersPostClient {
        let session = try session(request)
        _ = try await session.accessToken()

        return try TradersPostClient(tokenProvider: { try await session.accessToken() }, baseURL: api)
    }

    // MARK: The sign-in, as the client sees it

    private func about() throws -> Response {
        let at = "\(address)/oauth"

        return try json([
            "issuer": .string(address),
            "authorization_endpoint": "\(at)/authorize",
            "token_endpoint": "\(at)/token",
            "registration_endpoint": "\(at)/register",
            "revocation_endpoint": "\(at)/revoke",
            "response_types_supported": ["code"],
            "grant_types_supported": ["authorization_code"],
            "code_challenge_methods_supported": ["S256"],
            "token_endpoint_auth_methods_supported": ["none"],
            "authorization_response_iss_parameter_supported": true,
        ])
    }

    /// There is one client, this app's own.
    private func register() throws -> Response {
        try json(["client_id": "client", "token_endpoint_auth_method": "none"], status: .created)
    }

    /// Sends the person on to TradersPost. The client proves with its challenge that it is the one that asked.
    private func authorize(_ request: Request) async throws -> Response {
        let asked = fields(request.uri.query ?? "")
        let clientAddress = asked["redirect_uri"] ?? ""
        guard clientAddresses.contains(withoutPort(clientAddress)) else {
            throw Refused(400, "invalid_request", "This address is not one of the client of this app.")
        }
        guard asked["code_challenge_method"] == "S256", let challenge = asked["code_challenge"], !challenge.isEmpty
        else {
            throw Refused(400, "invalid_request", "A sign-in needs a code challenge.")
        }
        let traderspost = try await registration()
        let wanted = (asked["scope"] ?? "").split(separator: " ")
        let scopes = Self.scopes.filter { wanted.contains(Substring($0.rawValue)) }
        let ours = try traderspost.oauth.newAuthorizationRequest(
            redirectURI: "\(address)/oauth/back", scopes: scopes.isEmpty ? [.readAccount] : scopes)
        forgetOld()
        signIns[ours.state] = SignIn(
            clientAddress: clientAddress, clientState: asked["state"] ?? "", clientChallenge: challenge,
            traderspost: traderspost, ours: ours)

        return .redirect(to: ours.url.absoluteString, type: .found)
    }

    /// TradersPost sends the person here. The tokens stay, and the client gets a code of this server.
    private func back(_ request: Request) async throws -> Response {
        forgetOld()
        let query = request.uri.query ?? ""
        guard var signIn = signIns.removeValue(forKey: fields(query)["state"] ?? "") else {
            throw Refused(400, "invalid_request", "This sign-in is over. Start it again.")
        }
        let traderspost = signIn.traderspost
        var answer = [("state", signIn.clientState), ("iss", address)]
        do {
            let code = try OAuth.parseCallback(
                "\(address)/oauth/back?\(query)", state: signIn.ours.state, issuer: traderspost.issuer)
            signIn.tokens = try await traderspost.oauth.exchange(
                code: code, redirectURI: "\(address)/oauth/back", codeVerifier: signIn.ours.codeVerifier)
            traderspost.ends = .now + .seconds(registeredSeconds)
            let ourCode = newSecret()
            signIns[hash(ourCode)] = signIn
            answer.append(("code", ourCode))
        } catch {
            // Refused, or without an answer: the client is told in both cases.
            let saidNo = (error as? OAuthError)?.code == "access_denied"
            answer.append(("error", saidNo ? "access_denied" : "server_error"))
        }
        let mark = signIn.clientAddress.contains("?") ? "&" : "?"
        let sent = answer.map { "\($0)=\(escape($1))" }.joined(separator: "&")

        return .redirect(to: "\(signIn.clientAddress)\(mark)\(sent)", type: .found)
    }

    /// Takes the code, once, for a token of this server.
    private func token(_ sent: [String: String]) throws -> Response {
        forgetOld()
        guard let signIn = signIns.removeValue(forKey: hash(sent["code"] ?? "")), let tokens = signIn.tokens,
            sent["redirect_uri"] == signIn.clientAddress,
            OAuth.codeChallenge(sent["code_verifier"] ?? "") == signIn.clientChallenge
        else {
            return try json(["error": "invalid_grant"], status: .badRequest)
        }
        let token = newSecret()
        sessions[hash(token)] = Session(
            oauth: signIn.traderspost.oauth, tokens: tokens, ends: .now + .seconds(Self.sessionSeconds))
        var answer = try json([
            "access_token": .string(token),
            "token_type": "Bearer",
            "expires_in": .int(Self.sessionSeconds),
            "scope": .string(tokens.scopes.map(\.rawValue).joined(separator: " ")),
        ])
        answer.headers[.cacheControl] = "no-store"

        return answer
    }

    /// Signs out: here, and at TradersPost.
    private func revoke(_ sent: [String: String]) async throws -> Response {
        try await sessions.removeValue(forKey: hash(sent["token"] ?? ""))?.end()

        return Response(status: .ok)
    }

    // MARK: The calls

    /// Sends an allowed call to TradersPost, once. It is never repeated: an order without an answer may have reached the
    /// broker.
    private func passOn(_ request: Request, upTo limit: Int) async throws -> Response {
        let session = try session(request)
        let target = request.head.path ?? ""
        let path = String(target.prefix { $0 != "?" })
        guard !path.lowercased().contains("%2e"), allowed.contains(where: { $0.fits(request.method, path) }) else {
            throw Refused(403, "not_allowed_here", "The server of this app does not pass on this call.")
        }
        let body = try await request.body.collect(upTo: limit)
        do {
            var call = HTTPClientRequest(url: api.absoluteString + target)
            call.method = .init(rawValue: request.method.rawValue)
            for name in Self.sentOn {
                if let value = request.headers[name] { call.headers.add(name: name.rawName, value: value) }
            }
            call.headers.add(name: "authorization", value: "Bearer \(try await session.accessToken())")
            if body.readableBytes > 0 { call.body = .bytes(body) }
            let answer = try await http.execute(call, timeout: .seconds(30))
            var headers = HTTPFields()
            for name in Self.sentBack {
                if let value = answer.headers.first(name: name.rawName) { headers[name] = value }
            }

            return Response(
                status: .init(code: Int(answer.status.code)),
                headers: headers,
                body: .init(byteBuffer: try await answer.body.collect(upTo: .max))
            )
        } catch let error as Refused {
            throw error
        } catch {
            throw Refused(
                504, "no_answer", "TradersPost did not answer. The call may have arrived: look before you repeat it.")
        }
    }

    private func session(_ request: Request) throws -> Session {
        let sent = (request.headers[.authorization] ?? "").split(separator: " ", maxSplits: 1)
        guard sent.count == 2, sent[0].lowercased() == "bearer", let session = sessions[hash(String(sent[1]))],
            session.ends > .now
        else {
            throw Refused(401, "unauthorized", "Sign in first.")
        }

        return session
    }

    /// Makes this server known to TradersPost, at the first sign-in.
    private func registration() async throws -> Registered {
        if let registered, registered.ends > .now { return registered }
        var config = OAuthConfig(baseURL: api.absoluteString)
        let metadata = try await OAuth(config).discover()
        let app = try await OAuth(config).register(name: name, redirectURIs: ["\(address)/oauth/back"])
        config = config.withMetadata(metadata)
        config.clientID = app.clientID
        let registered = Registered(
            oauth: try OAuth(config), issuer: metadata.issuer, ends: .now + .seconds(registeredSeconds))
        self.registered = registered

        return registered
    }

    private func forgetOld() {
        signIns = signIns.filter { $0.value.ends > .now }
        sessions = sessions.filter { $0.value.ends > .now }
    }
}

/// Somebody who is signed in.
private actor Session {
    let ends: ContinuousClock.Instant
    private let oauth: OAuth
    private var tokens: TokenSet
    private var renewal: Task<Void, any Error>?

    init(oauth: OAuth, tokens: TokenSet, ends: ContinuousClock.Instant) {
        self.oauth = oauth
        self.tokens = tokens
        self.ends = ends
    }

    /// The token for TradersPost, renewed when it is about to end. Calls that come together wait for one renewal. It is a
    /// task of its own, so it goes on when the caller gives up.
    func accessToken() async throws -> String {
        if tokens.isExpired(margin: 60) {
            let renewal = self.renewal ?? Task { try await renew() }
            self.renewal = renewal
            try await renewal.value
        }

        return tokens.accessToken
    }

    /// Ends the sign-in at TradersPost, after a renewal that is still going on.
    func end() async throws {
        _ = try? await renewal?.value
        let token = tokens.refreshToken.isEmpty ? tokens.accessToken : tokens.refreshToken
        tokens = tokens.with(refreshToken: "")
        try await oauth.revoke(token)
    }

    private func renew() async throws {
        defer { renewal = nil }
        let refreshToken = tokens.refreshToken
        guard !refreshToken.isEmpty else { throw Refused.ended }
        // Gone before it is sent: sending one twice ends the whole sign-in.
        tokens = tokens.with(refreshToken: "")
        do {
            tokens = try await oauth.refresh(refreshToken: refreshToken)
        } catch let error as OAuthError {
            guard error.status == 429 else { throw Refused.ended }
            tokens = tokens.with(refreshToken: refreshToken)  // it was refused before it was spent
            throw error
        }
    }
}

extension TokenSet {
    fileprivate func with(refreshToken: String) -> TokenSet {
        TokenSet(
            accessToken: accessToken, tokenType: tokenType, refreshToken: refreshToken, scopes: scopes,
            expiresAt: expiresAt)
    }
}

/// 32 random bytes, as text.
private func newSecret() -> String { OAuth.newCodeVerifier() }

/// The SHA-256 of a secret, as text.
private func hash(_ secret: String) -> String { OAuth.codeChallenge(secret) }

/// On this computer the port can change, so it does not count there.
private func withoutPort(_ address: String) -> String {
    let here = address.wholeMatch(of: #/(http://(?:localhost|127\.0\.0\.1))(?::[0-9]+)?/?/#)

    return here.map { "\($0.1)/" } ?? address
}

private func json(
    _ body: JSONValue, status: HTTPResponse.Status = .ok, type: String = "application/json"
) throws -> Response {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .withoutEscapingSlashes

    return Response(
        status: status, headers: [.contentType: type],
        body: .init(byteBuffer: ByteBuffer(bytes: try encoder.encode(body))))
}

private func form(_ request: Request, upTo limit: Int) async throws -> [String: String] {
    fields(String(buffer: try await request.body.collect(upTo: limit)))
}

/// The fields of a query or a form. The first of a name counts.
private func fields(_ text: String) -> [String: String] {
    let pairs = text.split(separator: "&").map { pair in
        let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            .map { $0.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? "" }

        return (parts[0], parts.count > 1 ? parts[1] : "")
    }

    return Dictionary(pairs) { first, _ in first }
}

private func escape(_ text: String) -> String {
    let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    return text.addingPercentEncoding(withAllowedCharacters: plain) ?? ""
}
