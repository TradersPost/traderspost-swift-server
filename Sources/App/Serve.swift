import Foundation
import TradersPostRelay

/// Runs until the process is told to stop. Your own code is in App.swift.
public func serve(_ settings: Settings) async throws {
    guard let database = settings.database else { return try await serve(settings, store: nil) }
    try await Postgres.open(database) { store in try await serve(settings, store: store) }
}

private func serve(_ settings: Settings, store: (any Store)?) async throws {
    try await makeRelay(settings, store: store).serve(host: settings.host, port: settings.port) { port in
        say("The server listens on http://\(settings.host):\(port)")
    }
}

/// Prints a line at once, also when the output goes to a file. There is no access log: an address of a sign-in has a code in
/// it.
func say(_ line: String) {
    FileHandle.standardOutput.write(Data("\(line)\n".utf8))
}
