# Benchmarks

Measurements of firebase-swift's Realtime Database and Firestore against
upstream's (firebase-ios-sdk), on the same scenarios. The Firestore ones are
in [their own section](#firestore).

The port and upstream both define `FirebaseCore` and `FirebaseDatabase`, so
they can't be linked into one binary. There are separate packages instead:

| Package | What |
|---|---|
| `Scenarios` | The scenarios, fixtures (seeded, so every run sees the same bytes), REST seeding of the emulator, the JSON-lines result format and `bench-compare`. No Firebase dependency. |
| `Port` | `bench-port`: the scenarios against this repository's Database. `DatabaseMicro`: micro-benchmarks of the value paths, without a network ([benchmark](https://github.com/ordo-one/benchmark)). |
| `Upstream` | `bench-upstream`: the scenarios against upstream's Database (macOS). |
| `FirestorePort` | `bench-firestore-port`: the Firestore scenarios against this repository's Firestore. Apart from `Port`, so that the Database benchmarks don't build Firestore's C++ dependencies. |
| `FirestoreUpstream` | `bench-firestore-upstream`: the Firestore scenarios against upstream's Firestore, built from source (macOS). |
| `BackgroundProbe.swiftpm` | An iOS app for a device: how each transport copes with backgrounding and network changes ([README](BackgroundProbe.swiftpm/README.md)). |
| `UpstreamProbe.swiftpm` | The same app with firebase-ios-sdk's Database (11.8.0 or 13.2.0), for upstream #14188 ([README](BackgroundProbe.swiftpm/README.md#firebase-ios-sdk-itself-upstreamprobe)). |

## Running

```sh
Benchmarks/run.sh                       # every scenario, 5 iterations
Benchmarks/run.sh --iterations 10 --scenarios "S1 S3" --targets port
```

`run.sh` builds the executables (release), starts the Database emulator with
`firebase emulators:exec` (Java 21 and firebase-tools, see
`Tests/Emulator/README.md`), runs each scenario for each target in turn, and
prints a Markdown table of medians. Results go to
`Benchmarks/results/<revision>-<date>.jsonl`. Combine files with
`Benchmarks/Scenarios/.build/release/bench-compare results/a.jsonl results/b.jsonl`.

A target listed twice (`--targets "upstream port upstream port"`) runs again
once the emulator has warmed up, each turn on its own paths, so it starts from
the same data. The printed table combines a target's turns; the headline in
`Docs/DatabasePerformance.md` uses the second turns' records.

On Linux (upstream only builds for Apple platforms), `Benchmarks/run-linux.sh`
runs `run.sh` for the port in a `swift:6.2` container, Apple's `container` or
Docker, with the emulator in the same container:

```sh
Benchmarks/run-linux.sh --iterations 10
```

The port uses its default transport. To measure another one, set
`BENCHMARK_DATABASE_TRANSPORT` to `nio`, `networkFramework` or `urlSession`
(the results show it as the port's variant):

```sh
BENCHMARK_DATABASE_TRANSPORT=networkFramework Benchmarks/run.sh --targets port
```

Upstream runs twice: with its default main-queue callbacks and with a
background `callbackQueue`. The port calls back on its Database actor.

Micro-benchmarks:

```sh
swift package --build-system native --package-path Benchmarks/Port \
  --allow-writing-to-package-directory benchmark --target DatabaseMicro
```

(Set `BENCHMARK_DISABLE_JEMALLOC=true` where jemalloc isn't installed; the
malloc counts then aren't available. `--build-system native` is needed with
Xcode 27, whose build system can't build the plugin's malloc interposer.)

Each scenario process fails after 10 minutes (`--timeout <seconds>`), so a
hang shows up as an error instead of stalling the run.

## Scenarios

| ID | Scenario | Measured |
|---|---|---|
| S1 | Initial load: 10k children of 10 fields (about 3 MB of JSON), on a new connection | Connecting and the first value event |
| S2 | 10k child-added events, which the server pushes as 100 merges of 100 (REST `PATCH`) | From the first merge to the last event |
| S3 | S1, then `snapshot.data(as: [String: BenchItem].self)` in the callback | As S1; decode time separately |
| S4a | 2k writes, each awaited | All acknowledgements |
| S4b | 5k writes started together | All acknowledgements |
| S5 | A process caches the 10k children (`S5-prime`); new processes read them offline (`S5-cold`) | From creating the app to the cached value event |
| S6 | 50 concurrent transactions incrementing one counter | All completions |
| S6b | 3 clients, each incrementing one counter in 5 transactions in turn, at once, so the server rejects stale attempts | All completions; per iteration, the transactions' attempts (how often their blocks ran: mean, most) and how many gave up ("maxretry") |

S6b waits on the emulator for each round, and the emulator keeps getting faster
through the first target's whole run, so whichever target runs first is slower
(the port 12 ms against upstream's 8, or the other way round). Run it in turns
and compare the later ones:
`Benchmarks/run.sh --scenarios S6b-contended-transactions --iterations 15 --targets "port upstream port upstream port upstream"`.

Each record has wall-clock time, process CPU time, peak resident memory and
scenario-specific numbers. The emulator does the server's work for both
targets, so absolute times include it; compare targets, not absolute numbers.

## Choosing the transport

On a Mac's loopback all three transports load and stream about equally
fast (`results/360802cd-p7-transports.jsonl`): Network.framework and
URLSession use more CPU per message (S4a: about 280–310 ms against NIO's
190). Loopback says nothing about backgrounding or network changes, which
is what decides the default on iOS. The background probe measures those on
a device: Network.framework handled them best, so it's the default on iOS,
tvOS and visionOS (see "On a device" in
[Docs/DatabasePerformance.md](../Docs/DatabasePerformance.md#on-a-device)).

## Notes

- `@_spi(Benchmarking) import FirebaseDatabase` exposes the internal steps the
  micro-benchmarks call (`DatabaseBenchmarking`). It isn't API.

## Firestore

```sh
Benchmarks/run-firestore.sh                     # 4 rounds of 5 iterations, 10k documents
Benchmarks/run-firestore.sh --documents 1000 --targets port
```

`run-firestore.sh` builds both executables (release), runs them in turns so
both see the same machine load, and prints the comparison. It needs no
emulator: the scenario writes documents with the network disabled and reads
them back from the in-memory cache, so the numbers are the SDK's own work.
Results go to `Benchmarks/results/<revision>-firestore-<date>.jsonl`.

Upstream links a prebuilt Firestore unless `FIREBASE_SOURCE_FIRESTORE` is
set. The script sets it, and `FirestoreUpstream`'s manifest refuses to load
without it, so upstream is built from source like the port.

| ID | Scenario | Measured |
|---|---|---|
| F1 | 10k documents of `BenchItem` (as S3 decodes), read from the cache | `F1-query`: the query until its snapshot is there. Then over every document: `F1-bridge` (port only: the core's values copied into the bridge's C++ map), `F1-data` (`data()`, to `[String: Any]`), `F1-data-as` (`data(as: BenchItem.self)`) and, port only, `F1-data-as-foundation` (`Firestore.Decoder` on `data()`, as `data(as:)` decoded before it read the core's values in place). |
| F1-typed | 10k documents of `TypedItem`: a name, a `Timestamp`, a `Date` (stored as a timestamp), a `GeoPoint` and a `DocumentReference` | As F1: `F1-typed-query`, `F1-typed-data`, `F1-typed-data-as` and, port only, `F1-typed-data-as-foundation`. |
| F2 | The F1 documents written again, in `WriteBatch`es that are never committed (committing waits for a server) | Over every document: `F2-encode` (`Firestore.Encoder` to `[String: Any]`), `F2-bridge` (port only: that copied into the bridge's C++ map), `F2-encode-fields` (port only: the value encoded straight to the bridge's C++ map, as `setData(from:)` encodes it), `F2-set` (`setData(_:forDocument:)` with the encoded data, which the core parses and validates into a mutation) and `F2-set-from` (`setData(from:forDocument:)`, all of it). `F2-typed-…` does the same with `TypedItem`. |

Each step starts from the snapshot: the port's `data()` and `data(as:)` read
the core's values in place, so neither includes the bridge copy, and
`F1-data-as` doesn't include `data()` (`F1-data-as-foundation` does).
[Docs/FirestorePerformance.md](../Docs/FirestorePerformance.md) has the
results.
