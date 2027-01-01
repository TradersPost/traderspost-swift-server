import Foundation
import TradersPost
import TradersPostRelay

/// Your own code. Your server starts here.
struct App: Sendable {
    /// What the client may call: it can read everything, and open the live data. Anything else is refused, orders too. Add
    /// what your app needs, one line each, such as `Allowed(.post, "/v1/connection-accounts/[^/]+/orders")`.
    static let allowed = [
        Allowed(.get, "/v1(/[A-Za-z0-9%][A-Za-z0-9._~:=!%-]*)+"),
        Allowed(.post, "/v1/streaming/sessions"),
    ]

    /// What the client may ask for. Trading with real money is not in it.
    static let scopes: [Scope] = [.readAccount, .readTrading, .writeTradingPaper, .streamMarket, .streamTrading]

    let alerts = Alerts()

    /// Called when your code begins for a person: when their app opens live data, or with `ALWAYS_ON` as soon as they signed
    /// in and after each restart. What it subscribes to goes on until they close the app, or with `ALWAYS_ON` for as long as
    /// they are signed in.
    func start(_ person: Person) async throws {
        await person.subscribe(.trading, .ordersAndPositions())
        // Prices for a strategy of your own come the same way, from the data of TradersPost or of a broker account:
        //
        //     await person.subscribe(.market, .bars(["AAPL"], timeframe: ._1m, sources: ["traderspost"]))
    }

    /// Gets all of it, in order: orders, positions and prices. `person.client` is the SDK for the person.
    func happened(_ person: Person, _ message: StreamMessage) async throws {
        for text in await alerts.happened(message, to: person.accountID) { notify(person, text) }
    }

    /// Where an alert goes. Here it is only printed. A mail, a text message or a chat goes in its place.
    func notify(_ person: Person, _ text: String) {
        say(text)
    }

    /// Called before the client changes something, such as an order. Throw a `Refused` to refuse it, or change its `body`.
    func before(_ change: inout Change) async throws {}

    /// Calls of your own, for the person who is signed in.
    func addCalls(to relay: Relay) {
        relay.handle(.get, "/hello") { _, _, person in ["hello": person.name] }
    }
}

func makeRelay(_ settings: Settings, store: (any Store)? = nil) throws -> Relay {
    let app = App()
    var with = RelayConfiguration(
        name: "traderspost-swift-server",
        api: settings.api,
        address: settings.address,
        clientAddresses: settings.clientAddresses,
        allowed: App.allowed,
        scopes: App.scopes
    )
    with.store = store
    with.secret = settings.secret
    with.alwaysOn = settings.alwaysOn
    with.start = app.start
    with.happened = app.happened
    with.before = app.before
    with.logger.logLevel = .warning
    let relay = try Relay(with)
    app.addCalls(to: relay)

    return relay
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
    let api: String
    let address: String
    let clientAddresses: [String]
    /// Without a database sign-ins are in memory, and gone when the server stops.
    let database: String?
    let secret: String
    let alwaysOn: Bool

    public init(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        arguments: [String] = ProcessInfo.processInfo.arguments
    ) throws {
        func variable(_ name: String) -> String? { environment[name].flatMap { $0.isEmpty ? nil : $0 } }

        // With --demo it talks to the pretend TradersPost server that `npm run demo` of the client starts.
        let demo = arguments.contains("--demo")
        api = variable("TRADERSPOST_BASE_URL") ?? (demo ? "http://127.0.0.1:8898" : "https://api.traderspost.io")
        guard let port = Int(variable("PORT") ?? "8000") else { throw Unusable(name: "PORT") }
        self.port = port
        host = variable("HOST") ?? "127.0.0.1"
        address = variable("ADDRESS") ?? "http://127.0.0.1:\(port)"
        clientAddresses = variable("CLIENT_ADDRESSES")?.split(separator: " ").map(String.init) ?? Self.clientAddresses
        database = variable("DATABASE_URL")
        secret = variable("SECRET") ?? ""
        alwaysOn = variable("ALWAYS_ON") == "true"
    }
}

struct Unusable: Error, CustomStringConvertible {
    let name: String
    var description: String { "\(name) is not usable." }
}
