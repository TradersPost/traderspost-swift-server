import AsyncHTTPClient
import Foundation
import HTTPTypes
import Hummingbird
import TradersPost

/// Runs until the process is told to stop.
public func serve(_ settings: Settings) async throws {
    let http = makeHTTPClient()
    let router = makeRouter(
        api: settings.api, address: settings.address, clientAddresses: settings.clientAddresses, http: http)
    var app = Application(
        router: router,
        configuration: .init(address: .hostname(settings.host, port: settings.port)),
        onServerRunning: { _ in
            let line = "The server listens on http://\(settings.host):\(settings.port)\n"
            FileHandle.standardOutput.write(Data(line.utf8))
        }
    )
    app.logger.logLevel = .warning
    try await app.runService()
    try await http.shutdown()
}

func makeRouter(
    api: URL, address: String, clientAddresses: [String], http: HTTPClient, allowed: [Allowed] = Gate.allowed,
    registeredSeconds: Int = Gate.registeredSeconds
) -> Router<BasicRequestContext> {
    let gate = Gate(
        api: api,
        address: address,
        name: "traderspost-swift-server",
        clientAddresses: clientAddresses,
        http: http,
        allowed: allowed,
        registeredSeconds: registeredSeconds
    )
    let router = Router()
    // Any page may ask, as only the client has a token. There are no cookies.
    router.add(
        middleware: CORSMiddleware(
            allowOrigin: .all,
            allowHeaders: [.accept, .authorization, .contentType, HTTPField.Name("idempotency-key")!],
            allowMethods: [.get, .post, .put, .patch, .delete],
            exposedHeaders: ["*"]
        ))
    router.add(middleware: Failures())
    gate.addRoutes(to: router)

    // A call of your own, made with the SDK for the person who is signed in. Your server starts here.
    router.get("/hello") { request, _ in
        let account = try await gate.traderspost(request).account.get()

        return ["hello": account.name]
    }

    return router
}

/// TradersPost refused a call of your own, or did not answer.
private struct Failures<Context: RequestContext>: RouterMiddleware {
    func handle(
        _ request: Request, context: Context, next: (Request, Context) async throws -> Response
    ) async throws -> Response {
        do {
            return try await next(request, context)
        } catch let error as TradersPostError {
            throw failed(error.status.flatMap { $0 >= 400 ? $0 : nil } ?? 502)
        } catch is OAuthError {
            throw failed(502)
        }
    }

    private func failed(_ status: Int) -> Refused {
        Refused(status, "traderspost_failed", "TradersPost did not do this.")
    }
}

/// What the calls are passed on with. It sends a call once and never again by itself, which `URLSession` does not promise,
/// and follows no redirect.
func makeHTTPClient() -> HTTPClient {
    var configuration = HTTPClient.Configuration(redirectConfiguration: .disallow)
    configuration.networkFrameworkWaitForConnectivity = false

    return HTTPClient(configuration: configuration)
}

public struct Settings: Sendable {
    /// Where a sign-in may go back to: the client of this app, in a browser on this computer and on a phone. The last is the
    /// `scheme` in its app.json.
    static let clientAddresses = [
        "http://localhost/",
        "http://127.0.0.1/",
        "com.example.traderspostswiftserver://signed-in",
    ]

    let host: String
    let port: Int
    let api: URL
    let address: String
    let clientAddresses: [String]

    public init(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        arguments: [String] = ProcessInfo.processInfo.arguments
    ) throws {
        func variable(_ name: String) -> String? { environment[name].flatMap { $0.isEmpty ? nil : $0 } }

        // With --demo it talks to the pretend TradersPost server that `npm run demo` of the client starts.
        let demo = arguments.contains("--demo")
        let base = variable("TRADERSPOST_BASE_URL") ?? (demo ? "http://127.0.0.1:8898" : "https://api.traderspost.io")
        guard let api = URL(string: base) else { throw Unusable(name: "TRADERSPOST_BASE_URL") }
        guard let port = Int(variable("PORT") ?? "8000") else { throw Unusable(name: "PORT") }
        self.api = api
        self.port = port
        host = variable("HOST") ?? "127.0.0.1"
        address = variable("ADDRESS") ?? "http://127.0.0.1:\(port)"
        clientAddresses = variable("CLIENT_ADDRESSES")?.split(separator: " ").map(String.init) ?? Self.clientAddresses
    }

    struct Unusable: Error, CustomStringConvertible {
        let name: String
        var description: String { "\(name) is not usable." }
    }
}
