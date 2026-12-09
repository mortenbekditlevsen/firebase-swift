# Background probe

An iOS app that measures how the Realtime Database's transports cope with
backgrounding and network changes on a real device. It's for choosing the
default transport on Apple platforms (see [Benchmarks/README.md](../README.md)).

On each return to the foreground, the app writes a new value over REST, which
doesn't go through the connection. It then times how long the connection takes
to deliver that change. A connection that died in the background but still
reports `.info/connected` as true never delivers it. Upstream's NSURLSession
transport had that problem in #14188, #13877 and #13855.

## Running it

1. Pick a database. Either:
   - **A Realtime Database you own.** Give it rules that open only the probe's
     path:

     ```json
     { "rules": { "probe": { ".read": true, ".write": true } } }
     ```

     The URL is `https://<project>-default-rtdb.firebaseio.com`, or the
     region's URL.
   - **The Database emulator on your Mac.** Run
     `firebase emulators:start --only database` with `"host": "0.0.0.0"` for
     the database in `firebase.json`. The URL is then
     `http://<your Mac's address>:9000?ns=demo-probe`. A device on the same
     Wi-Fi reaches it, but over cellular it can't, so the network-switch
     scenarios need a real database.
2. Open this folder in Xcode, select the `BackgroundProbe` target, and under
   Signing & Capabilities set your team. Then run it on the phone.
3. Enter the URL, pick a transport and tap **Start**. Start and Stop each ask
   for an optional comment: the plan when starting, and anything that
   happened while recording (a call, a tunnel, a step done differently) when
   stopping.
4. Pick a scenario, do what it says, and come back. Each return to the
   foreground is one test, and so is each network change while the app is
   open. Repeat each scenario a few times for each transport,
   and switch scenarios and transports in the app as you go.

| Scenario | What to do |
|---|---|
| Background 30 s, 5 min, 30 min | Leave the app for that long, then open it again |
| Screen off 10 min | Lock the phone with the app open, unlock it after 10 minutes |
| Wi-Fi → cellular, cellular → Wi-Fi | Turn Wi-Fi off or on in Control Center with the app open |
| Airplane mode | On for a minute, then off, with the app open |
| Low Power Mode | Turn it on, then repeat a background scenario |
| Network change in the background | Background the app on Wi-Fi, change networks while it's away (leave the house, or turn Wi-Fi off), wait a few minutes, then open it again |

## Replaying upstream's URLSession WebSocket (#14188)

Upstream used `NSURLSessionWebSocketTask` on iOS from 10.27.0 to 11.8.0.
Its users saw the Database stop syncing after the app had been in the
background until they killed the app (#14188, #13877, #13855). Upstream went
back to SocketRocket in 11.9.0 without finding the cause.

| Versions | WebSocket on iOS | On resigning active | Reports |
|---|---|---|---|
| ≤ 10.25 | SocketRocket | | fine |
| 10.27 – 11.1 | `NSURLSessionWebSocketTask` | closes the socket | extra disconnects (#13529) |
| 11.2 – 11.8 | `NSURLSessionWebSocketTask` | nothing | never reconnects (#14188, #13877, #13855) |
| ≥ 11.9 | SocketRocket | | fine |

The transport **URLSession as upstream 11.2–11.8** replays 11.8.0's
`FWebSocketConnection.m` (see `UpstreamReplayTransport.swift`). Turn
**Connection checks** off as well, since upstream didn't check its connection
on network changes or on returning to the foreground. The log then shows what
the task itself reported (`transport` events): `didOpen`, `didClose`, receive
and send failures (upstream ignored the latter), `didCompleteWithError` (which
upstream didn't implement), and the task's state on each return to the
foreground and on each test that timed out.

A test that times out with the task still `running` and no failure reported is
#14188: the connection died without the task saying so. Wait the full 60
seconds in this mode.

Ruled out so far, on a Mac against the emulator: after `close()`, upstream
calls `receive` again on each failure, which loops (about 290,000 failures a
second). But `didClose` arrives at once, even when the server never answers,
and dropping the task there ends the loop after one failure.

Not reproduced so far, on devices with iOS 27 and iOS 18, after up to 38
minutes in the background: when the socket died during suspension, iOS failed
the pending `receive` as the app came back (`ECONNABORTED` or `ENOTCONN`), and
the replay reconnected within a second, as upstream would.

## firebase-ios-sdk itself (UpstreamProbe)

The replay covers upstream's WebSocket, but not the rest of its connection:
`FConnection`, `FPersistentConnection`, and their reconnects. The
[UpstreamProbe](../UpstreamProbe.swiftpm) app is this probe with
firebase-ios-sdk's own Database instead of the port's. It shares this
folder's model and UI (as symlinks) and listens with `observe(_:with:)`, as
apps did.

Its `Package.swift` sets the release in `sdkVersion`:
- `11.8.0`, the last release with the URLSession WebSocket of #14188;
- `13.2.0`, with SocketRocket, the release the port is synced to.

Each release is its own app (`Upstream 11.8.0`, with the bundle ID
`dev.firebase-swift.UpstreamProbe.v11-8-0`), so both can be installed side by
side, each with its own log. To switch, change `sdkVersion`, set your team
again if Xcode asks, and run.

The log has no `transport` events there, since upstream's socket can't be
asked, and no `checks`. A test that times out in 11.8.0 but not in the replay
puts the cause outside the socket; in 13.2.0 it would put it outside
URLSession.

## Results

The **Results** section shows, for each transport and scenario:
- the number of tests;
- the median and worst time until the change arrived;
- how many tests got nothing within 60 seconds ("never recovered");
- spurious disconnects: `.info/connected` going false while the app was in the
  foreground, other than within a minute of a network change.

**Test now** starts a test by hand.

**Share the log** exports every event as JSON Lines (`probe-log.jsonl`). Each
line carries:
- the transport and scenario;
- the network (Wi-Fi, cellular, offline);
- whether Low Power Mode was on;
- `checks`: whether the connection checks were on (from version 4; none
  for firebase-ios-sdk);
- `sdk`: the Database, `firebase-swift` or `firebase-ios-sdk <version>` (from
  version 5);
- for a test's events, the milliseconds since the test started;
- for `started` and `stopped` events, the `comment` entered, if any;
- the log format's `version`: none before version 2, which added the
  `testStarted` events, tests on network changes, and every path update.
  Version 3 added the `stopped` events and the comments; version 4 the
  `transport` events and `checks`; version 5 `sdk`.

A test starts with a `testStarted` event, whose detail says what started it:
`foreground`, `network change` or `Test now`.

The events are also signposts (subsystem `dev.firebase-swift.BackgroundProbe`),
so you can watch them in Instruments.

For a run without tapping, for example in the Simulator, launch the app with
`-autostart -databaseURL <url> -transport nio|networkFramework|urlSession|upstreamURLSession`,
and `-checks NO` to turn the connection checks off. UpstreamProbe needs only
`-autostart -databaseURL <url>`.
