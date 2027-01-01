import Foundation
import Logging
import NIOSSL
import PostgresNIO
import TradersPostRelay

/// Keeps the sign-ins in PostgreSQL. To keep them somewhere else, write the five functions of `Store` for it and give that in
/// Serve.swift.
///
/// Values and claims are in one table. What it gets is encrypted already. The times are those of the database, which all
/// processes share.
struct Postgres: Store {
    private static let logger: Logger = {
        var logger = Logger(label: "postgres")
        logger.logLevel = .warning

        return logger
    }()

    private let client: PostgresClient

    /// Connects, makes the table, and closes the connections when `work` is done.
    static func open<Value: Sendable>(
        _ address: String, _ work: @Sendable (Postgres) async throws -> Value
    ) async throws -> Value {
        let address = try DatabaseAddress(address)
        try await readable {
            // First one connection alone, which says at once when the database does not work.
            let first = try await PostgresConnection.connect(
                configuration: address.connection, id: 0, logger: logger)
            do {
                try await makeTable(first)
            } catch {
                try? await first.close()
                throw error
            }
            try await first.close()
        }
        let client = PostgresClient(configuration: address.client, backgroundLogger: logger)
        let running = Task { await client.run() }
        defer { running.cancel() }

        return try await work(Postgres(client: client))
    }

    private static func makeTable(_ connection: PostgresConnection) async throws {
        // The lock is for processes that start at the same time. It ends with the connection.
        for statement: PostgresQuery in [
            "SELECT pg_advisory_lock(hashtext('traderspost_server'))",
            """
            CREATE TABLE IF NOT EXISTS traderspost_server
            (key text PRIMARY KEY, value bytea, holder text, ends timestamptz NOT NULL)
            """,
            "CREATE INDEX IF NOT EXISTS traderspost_server_ends ON traderspost_server (ends)",
        ] {
            _ = try await connection.query(statement, logger: logger).collect()
        }
    }

    private func ask(_ query: PostgresQuery) async throws -> [PostgresRow] {
        try await Self.readable { try await client.query(query, logger: Self.logger).collect() }
    }

    /// The errors of PostgresNIO do not say what is wrong when they are printed.
    private static func readable<Value: Sendable>(_ work: () async throws -> Value) async throws -> Value {
        do {
            return try await work()
        } catch let error as PSQLError {
            let why = error.serverInfo?[.message] ?? error.underlying.map { "\($0)" } ?? "\(error.code)"
            throw DatabaseFailed(description: "The database does not work: \(why)")
        }
    }

    func get(_ key: String) async throws -> Data? {
        try await ask("SELECT value FROM traderspost_server WHERE key = \(key) AND ends > now()")
            .first?.decode(Data.self)
    }

    func put(_ key: String, _ value: Data, ends: Date) async throws {
        _ = try await ask("DELETE FROM traderspost_server WHERE ends < now() - interval '1 minute'")
        _ = try await ask(
            """
            INSERT INTO traderspost_server (key, value, ends) VALUES (\(key), \(value), \(ends))
            ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value, ends = EXCLUDED.ends
            """)
    }

    func delete(_ key: String) async throws -> Bool {
        try await ask("DELETE FROM traderspost_server WHERE key = \(key) RETURNING ends > now()")
            .first?.decode(Bool.self) ?? false
    }

    func keys(_ prefix: String) async throws -> [String] {
        try await ask("SELECT key FROM traderspost_server WHERE starts_with(key, \(prefix)) AND ends > now()")
            .map { try $0.decode(String.self) }
    }

    /// One statement, so that two processes cannot both get the key.
    func claim(_ key: String, holder: String, lasts: Duration) async throws -> Bool {
        let seconds = Double(lasts.components.seconds) + Double(lasts.components.attoseconds) / 1e18

        return try await ask(
            """
            INSERT INTO traderspost_server AS held (key, holder, ends)
            VALUES (\("claim \(key)"), \(holder), now() + make_interval(secs => \(seconds)))
            ON CONFLICT (key) DO UPDATE SET holder = EXCLUDED.holder, ends = EXCLUDED.ends
            WHERE held.holder = EXCLUDED.holder OR held.ends <= now() RETURNING 1
            """
        ).count == 1
    }
}

struct DatabaseFailed: Error, CustomStringConvertible {
    let description: String
}

/// An address such as `postgres://user:password@host:5432/database?sslmode=require`.
struct DatabaseAddress {
    let host: String
    let port: Int
    let user: String
    let password: String?
    let database: String?
    /// As in `psql`: `disable`, `prefer`, `require`, `verify-ca` or `verify-full`. Only the last two look at the certificate.
    let sslMode: String

    init(_ address: String) throws {
        guard let parts = URLComponents(string: address), ["postgres", "postgresql"].contains(parts.scheme),
            let host = parts.host, !host.isEmpty, let user = parts.user
        else { throw Unusable(name: "DATABASE_URL") }
        self.host = host
        self.user = user
        port = parts.port ?? 5432
        password = parts.password
        let name = parts.path.dropFirst()
        database = name.isEmpty ? nil : String(name)
        sslMode = parts.queryItems?.first { $0.name == "sslmode" }?.value ?? "prefer"
        guard ["disable", "prefer", "require", "verify-ca", "verify-full"].contains(sslMode) else {
            throw Unusable(name: "The sslmode in DATABASE_URL")
        }
    }

    private var certificates: TLSConfiguration {
        var configuration = TLSConfiguration.makeClientConfiguration()
        configuration.certificateVerification =
            switch sslMode {
            case "verify-full": .fullVerification
            case "verify-ca": .noHostnameVerification
            default: .none
            }

        return configuration
    }

    var client: PostgresClient.Configuration {
        let tls: PostgresClient.Configuration.TLS =
            switch sslMode {
            case "disable": .disable
            case "prefer": .prefer(certificates)
            default: .require(certificates)
            }

        return .init(host: host, port: port, username: user, password: password, database: database, tls: tls)
    }

    var connection: PostgresConnection.Configuration {
        get throws {
            let tls: PostgresConnection.Configuration.TLS =
                switch sslMode {
                case "disable": .disable
                case "prefer": .prefer(try NIOSSLContext(configuration: certificates))
                default: .require(try NIOSSLContext(configuration: certificates))
                }

            return .init(host: host, port: port, username: user, password: password, database: database, tls: tls)
        }
    }
}
