import TradersPost

/// An example of your own code: it tells of every fill. With `ALWAYS_ON` it does so when no app is open too. `notify` in
/// App.swift sends it where you want it.
actor Alerts {
    /// An account at a broker, of a person.
    private struct Account: Hashable {
        let person: String
        let id: String?
        let mode: TradingMode?

        init(_ person: String, _ context: StreamContext) {
            self.person = person
            id = context.connectionAccountId
            mode = context.mode
        }
    }

    private struct Key: Hashable {
        let account: Account
        let order: String
    }

    /// How much of each order was filled when it was last heard of.
    private var filled: [Key: String] = [:]
    /// The accounts whose orders were heard of before.
    private var known: Set<Account> = []

    /// What there is to tell.
    func happened(_ message: StreamMessage, to person: String) -> [String] {
        switch message {
        case .order(let update):
            let account = Account(person, update.context)
            guard isNews(update.order, in: account) else { return [] }
            guard let fill = update.fill else { return [describe(update.order)] }
            let order = update.order

            return ["Filled: \(order.side.rawValue) \(fill.quantity) \(order.symbol) at \(fill.price)."]
        case .snapshot(let snapshot):
            guard case .orders(let orders) = snapshot.items else { return [] }
            // The first one says what was there before. A later one comes after an interruption, and tells what was missed.
            let account = Account(person, snapshot.context)
            let missed = known.contains(account)
            if snapshot.part == snapshot.parts { known.insert(account) }
            let news = orders.filter { isNews($0, in: account) }

            return missed ? news.map(describe) : []
        default: return []
        }
    }

    /// Whether more of the order is filled than was known.
    private func isNews(_ order: Order, in account: Account) -> Bool {
        guard let id = order.id else { return false }
        let before = filled.updateValue(order.filledQuantity, forKey: Key(account: account, order: id))

        return order.filledQuantity != before && order.filledQuantity.contains { !"0.".contains($0) }
    }

    private func describe(_ order: Order) -> String {
        let price = order.averageFillPrice.map { " at \($0)" } ?? ""

        return "Filled: \(order.side.rawValue) \(order.filledQuantity) \(order.symbol)\(price)."
    }
}
