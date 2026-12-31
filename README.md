# traderspost-swift-server

**The server of a trading app on [TradersPost](https://traderspost.io), in Swift, for you and your AI coding agent to build on.** People sign in through it. It keeps
their TradersPost tokens, and it decides what the app may do.

It uses the [TradersPost Swift SDK](https://github.com/TradersPost/traderspost-swift-sdk).

## Start

You need [Swift](https://www.swift.org/install/) 6 or newer, and [Node](https://nodejs.org) 24 or newer for the app. With the [TradersPost command line](https://github.com/TradersPost/traderspost-cli):

```bash
tp new my-app --server swift
```

It makes an app for iPhone, Android, the Mac and the browser in `client/`, and this server in `server/`. They already work together. In `server/`:

```bash
swift package resolve
swift run --quiet Main --demo
```

In `client/`, in a terminal of its own:

```bash
npm ci
npm run demo
```

The app opens in your browser, on invented accounts and prices. You need no TradersPost account for it. Choose "Sign in to TradersPost", then "Allow".

## How it works

To the client this server looks like TradersPost: the same sign-in and the same calls. So the client uses the TradersPost SDK as always, with another address.

- **The sign-in** goes from the client to this server, on to TradersPost, and back. The tokens of TradersPost stay here. The client gets a token of this server.
- **Calls** go through this server, which adds the token. It passes on only what `allowed` in [`Sources/App/Gate.swift`](Sources/App/Gate.swift) lists: everything that reads, and opening the live
  stream. **Orders are refused until you add them.** A call is sent once and never repeated.
- **Prices** come to the client straight from TradersPost, with a ticket that this server gets for it.
- **Your own code** starts at `/hello` in [`Sources/App/App.swift`](Sources/App/App.swift), which calls TradersPost for the person who is signed in.

## Settings

| Variable | What it is |
| -------- | ---------- |
| `PORT` and `HOST` | Where it listens: 8000, and only on this computer |
| `ADDRESS` | Its public address, such as `https://api.example.com`. People come back to it from TradersPost |
| `CLIENT_ADDRESSES` | Where a sign-in may go back to, with spaces between: `https://app.example.com/ com.example.myapp://signed-in` |
| `TRADERSPOST_BASE_URL` | Another TradersPost server, such as a pretend one |

**The public API is not open to everyone yet.** Until it is, use the invented accounts. The [documentation](https://docs.traderspost.io) has the news.

## Before you give it to others

- Set `ADDRESS` and `CLIENT_ADDRESSES`, and put `ADDRESS` in `client/.env`. When you change `scheme` in the `app.json` of the client, change it in `CLIENT_ADDRESSES` too.
- Serve it over HTTPS, and limit how often one address may call it.
- Who is signed in is kept in memory, by one process. After a restart people sign in again. To keep it, or to run more than one process, use a store that
  encrypts the tokens, and one lock for all.
- Everybody with a TradersPost account can sign in. Say in your code who may, if that is not what you want.

## License

[Apache 2.0](LICENSE)
