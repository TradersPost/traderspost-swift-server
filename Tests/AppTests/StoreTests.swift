import Foundation
import TradersPostRelay
import XCTest

@testable import App

final class StoreTests: XCTestCase {
    /// Runs a test with the store in memory and, with `TEST_DATABASE_URL`, with the one in PostgreSQL. Add yours: all must do
    /// the same.
    private func each(_ test: @Sendable (any Store) async throws -> Void) async throws {
        try await test(MemoryStore())
        guard let address = ProcessInfo.processInfo.environment["TEST_DATABASE_URL"] else {
            return print("PostgreSQL is not tested: TEST_DATABASE_URL is not set.")
        }
        // Processes that start at the same time.
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<5 { group.addTask { try await Postgres.open(address) { _ in } } }
            try await group.waitForAll()
        }
        try await Postgres.open(address) { try await test($0) }
    }

    func testAStoreKeepsWhatItShould() async throws {
        try await each { store in
            let key = "test/\(UUID())/"
            func put(_ name: String, _ value: String, _ lasts: TimeInterval) async throws {
                try await store.put(key + name, Data(value.utf8), ends: Date() + lasts)
            }
            func get(_ name: String) async throws -> String? {
                try await store.get(key + name).map { String(decoding: $0, as: UTF8.self) }
            }
            let none = try await get("a")
            try await put("a", "one", 3600)
            try await put("a", "two", 3600)
            try await put("old", "gone", -1)
            let (two, old) = (try await get("a"), try await get("old"))
            XCTAssertEqual([none, two, old], [nil, "two", nil])
            let keys = try await store.keys(key)
            XCTAssertEqual(keys, ["\(key)a"])
            // Of many at the same time one takes it, and one gets the claim.
            let (took, claimed) = try await withThrowingTaskGroup(of: (Bool, Bool).self) { group in
                for number in 0..<20 {
                    group.addTask {
                        let took = try await store.delete("\(key)a")
                        let claimed = try await store.claim("\(key)a", holder: "\(number)", lasts: .seconds(3600))

                        return (took, claimed)
                    }
                }

                return try await group.reduce(into: (0, 0)) { all, one in
                    if one.0 { all.0 += 1 }
                    if one.1 { all.1 += 1 }
                }
            }
            XCTAssertEqual([took, claimed], [1, 1])
            // A claim is not a value.
            let value = try await get("a")
            XCTAssertNil(value)
        }
    }

    func testAClaimCanBeLongerGivenBackAndRunOut() async throws {
        try await each { store in
            let key = "test/\(UUID())"
            var got: [Bool] = []
            for (holder, lasts) in [
                ("one", 3_600_000), ("two", 3_600_000), ("two", 0), ("one", 3_600_000), ("one", 0), ("two", 300),
                ("one", 3_600_000),
            ] {
                got.append(try await store.claim(key, holder: holder, lasts: .milliseconds(lasts)))
            }
            XCTAssertEqual(got, [true, false, false, true, true, true, false])
            try await Task.sleep(for: .milliseconds(400))
            let after = try await store.claim(key, holder: "one", lasts: .seconds(3600))
            XCTAssertTrue(after, "It did not run out.")
        }
    }
}
