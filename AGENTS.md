# Rules for working on this server

For AI coding agents and for people. It is the server of a trading app on [TradersPost](https://docs.traderspost.io), made with
[traderspost-swift-relay](https://github.com/TradersPost/traderspost-swift-relay#readme) and the [TradersPost Swift SDK](https://github.com/TradersPost/traderspost-swift-sdk#readme). Read the README of the SDK before you call something new: never guess a name.

## Commands

| Command | What it does |
| ------- | ------------ |
| `swift run --quiet Main --demo` | Runs the server on the invented accounts that `npm run demo` of the client starts. **Use this while you work** |
| `swift run --quiet Main` | Runs it with the real TradersPost |
| `swift test` | The tests. They need no account and no network. With `TEST_DATABASE_URL` they test PostgreSQL too |
| `swift format lint --strict --recursive Package.swift Sources Tests && swift test` | Everything that has to pass before a change is done |
| `swift format --in-place --recursive Package.swift Sources Tests` | Formats the code |

## Where things are

| File | What is in it |
| ---- | ------------- |
| `Sources/App/App.swift` | **Your own code starts here.** `allowed`, `scopes` and the settings too |
| `Sources/App/Alerts.swift` | An example of your own code: it tells of every fill |
| `Sources/App/Postgres.swift` | Keeps the sign-ins in PostgreSQL. The protocol `Store` of the relay says what another store must do |
| `Sources/App/Serve.swift`, `Sources/Main/main.swift` | Start the server |

`traderspost.json` has the commands for tools.

The sign-in, the calls, the live data and the encryption are in the package [traderspost-swift-relay](https://github.com/TradersPost/traderspost-swift-relay). After
`swift package resolve` its source is in `.build/checkouts/traderspost-swift-relay`: `Configuration.swift`, `Relay.swift` and `Person.swift` there show what it offers.
Never copy it into this app: `swift package update traderspost-swift-relay` brings its fixes.

## Never break these

1. **A token of TradersPost never leaves this server.** Not in an answer, an address, a log or an error. The client has a token of this server and nothing else.
2. **Never send an order again by yourself,** and never let an HTTP library do it. When an order got no answer, the broker may have it: look at the orders first.
3. **Allow only the calls the app needs.** Add one line to `allowed` for each, as narrow as it can be, and a test that its neighbors are still refused.
4. **One renewal of a token at a time,** in all processes together. TradersPost ends a sign-in when it gets a refresh token that it already renewed.
5. **A sign-in only goes back to `CLIENT_ADDRESSES`.** Never to an address that merely looks like one of them.
6. **No cookies.** The token comes in the `Authorization` header. With a cookie any page could make calls for the person.
7. **Trade in paper accounts unless the person says otherwise.** Real money needs `write:trading:live` in `scopes` and a clear yes from them.
8. **Everybody trades only in accounts of their own.** Never use one person's sign-in for another, and never copy trades between people. TradersPost does not allow it.
9. **Never use a real account to try something.**
10. **`happened` can hear a thing twice, and miss one.** After an interruption there is a snapshot of what is true now. Compare it with what you knew, as
    `Alerts.swift` does, before you act. Code that sends orders must look at the open orders and the position first.
11. **After a restart your own code knows nothing.** Only sign-ins are kept. What else must last goes in a database.
12. **Without `ALWAYS_ON` your own code stops when the app is closed.** Say so to the person who asks for an alert or a strategy, and that it needs a host that
    never sleeps.
13. **More than one process can run.** What is in memory is in one of them only. Your own code runs for a person in one at a time.

A change of what the server does comes with a test.

## About this server

Nothing yet. Say here what it does, for whom, and what was decided, so that the next agent knows it too.
