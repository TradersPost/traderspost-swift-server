# Rules for working on this server

For AI coding agents and for people. It is the server of a trading app on [TradersPost](https://docs.traderspost.io), made with the
[TradersPost Swift SDK](https://github.com/TradersPost/traderspost-swift-sdk#readme). Read the README of the SDK before you call something new: never guess a name.

## Commands

| Command | What it does |
| ------- | ------------ |
| `swift run --quiet Main --demo` | Runs the server on the invented accounts that `npm run demo` of the client starts. **Use this while you work** |
| `swift run --quiet Main` | Runs it with the real TradersPost |
| `swift test` | The tests. They need no account and no network |
| `swift format lint --strict --recursive Package.swift Sources Tests && swift test` | Everything that has to pass before a change is done |
| `swift format --in-place --recursive Package.swift Sources Tests` | Formats the code |

## Where things are

| File | What is in it |
| ---- | ------------- |
| `Sources/App/App.swift` | **`/hello`: your own code starts here.** The settings too |
| `Sources/App/Gate.swift` | The sign-in, `allowed` and `scopes`, and passing calls on |
| `Sources/Main/main.swift` | Starts the server |
| `Tests/AppTests/GateTests.swift` | The tests, with a TradersPost that is made up |

`traderspost.json` has the commands for tools.

## Never break these

1. **A token of TradersPost never leaves this server.** Not in an answer, an address, a log or an error. The client has a token of this server and nothing else.
2. **Never send an order again by yourself,** and never let an HTTP library do it. When an order got no answer, the broker may have it: look at the orders first.
3. **Allow only the calls the app needs.** Add one line to `allowed` for each, as narrow as it can be, and a test that its neighbors are still refused.
4. **A refresh token is sent once.** Sending one twice ends the sign-in. It is dropped before it is sent, and one renewal runs at a time.
5. **A sign-in only goes back to `CLIENT_ADDRESSES`.** Never to an address that merely looks like one of them.
6. **No cookies.** The token comes in the `Authorization` header. With a cookie any page could make calls for the person.
7. **Trade in paper accounts unless the person says otherwise.** Real money needs `write:trading:live` in `scopes` and a clear yes from them.
8. **Everybody trades only in accounts of their own.** Never use one person's sign-in for another, and never copy trades between people. TradersPost does not allow it.
9. **Never use a real account to try something.**

A change of what the server does comes with a test.

## About this server

Nothing yet. Say here what it does, for whom, and what was decided, so that the next agent knows it too.
