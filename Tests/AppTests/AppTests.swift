import TradersPost
import XCTest

@testable import App

final class AppTests: XCTestCase {
    /// An order as TradersPost sends it. The price is the average of its fills.
    private func order(_ id: String, _ filled: String) -> String {
        """
        {"id": "\(id)", "symbol": "AAPL", "asset_class": "us_equity", "side": "buy", "instruction": "buy",
        "type": "market", "status": "new", "quantity": "10", "filled_quantity": "\(filled)", "time_in_force": "day",
        "extended_hours": false, "order_class": "simple", "average_fill_price": "200", "legs": []}
        """
    }

    private let account = #""context": {"connection_account_id": "a", "mode": "paper"}"#

    private func snapshot(_ orders: String...) -> StreamMessage {
        .decode(
            """
            {"type": "snapshot", "ts": "2026-01-01T00:00:00Z", "as_of": "2026-01-01T00:00:00Z", "seq": 1,
            "subscriptions": ["s"], "channel": "orders", "reason": "subscribe", "part": 1, "parts": 1, \(account),
            "data": {"orders": [\(orders.joined(separator: ","))]}}
            """)
    }

    private func changed(_ order: String, fill: String = "null") -> StreamMessage {
        .decode(
            """
            {"type": "order", "ts": "2026-01-01T00:00:00Z", "seq": 1, "subscriptions": ["s"], "channel": "orders",
            "event": "filled", \(account), "data": {"order": \(order), "fill": \(fill)}}
            """)
    }

    func testAFillIsToldOnceAlsoWhenItWasMissed() async {
        let alerts = Alerts()
        var told: [String] = []
        for message in [
            snapshot(order("before", "5"), order("works", "0")),
            changed(order("works", "0")),
            changed(order("works", "3"), fill: #"{"quantity": "3", "price": "199"}"#),
            changed(order("works", "3")),  // the same once more
            snapshot(order("before", "5"), order("works", "10")),
            snapshot(order("before", "5"), order("works", "10")),
        ] {
            if case .unknown(let what) = message { XCTFail("The test is wrong: \(what)") }
            told += await alerts.happened(message, to: "one")
        }
        XCTAssertEqual(told, ["Filled: buy 3 AAPL at 199.", "Filled: buy 10 AAPL at 200."])
    }

    func testTheSettingsWork() throws {
        XCTAssertNoThrow(try makeRelay(Settings(environment: [:], arguments: [])))
        XCTAssertEqual(try Settings(environment: [:], arguments: ["--demo"]).api, "http://127.0.0.1:8898")
        XCTAssertThrowsError(try Settings(environment: ["PORT": "x"], arguments: []))
        let address = try DatabaseAddress("postgres://me:p%40ss@db.test/app?sslmode=require")
        XCTAssertEqual(
            [address.host, address.user, address.password, address.database], ["db.test", "me", "p@ss", "app"])
        XCTAssertEqual(address.port, 5432)
        XCTAssertThrowsError(try DatabaseAddress("mysql://me@db.test/app"))
    }
}
