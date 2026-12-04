# Firestore: performance

How fast the port reads Firestore documents, compared with upstream
(firebase-ios-sdk 13.2.0, built from source), and where the time goes. The
benchmark is F1 in [Benchmarks](../Benchmarks/README.md#firestore): 10k
documents of `BenchItem` (ten fields: strings, numbers, a bool and an array,
as the Database's S3 decodes), written with the network disabled and read
back from the in-memory cache, so neither a server nor the disk is involved.

## Where the time went

Before the decoder below, `Benchmarks/results/e7f8fd85-firestore-20261127-104214.jsonl`,
medians of 20, port and upstream in turns:

| Step | Port | Upstream | Port vs upstream |
|---|---:|---:|---:|
| Query from the cache (`F1-query`) | 59 ms | 61 ms | same |
| `data()` (`F1-data`) | 18 ms | 13 ms | 1.4× slower |
| `data(as: BenchItem.self)` (`F1-data-as`) | **100 ms** | 176 ms | 1.8× faster |

The query is the C++ core's work, which the two share: running the query on
the cache and building the snapshot. Everything after it is per document, so
it's the steps in between that differ:

| Per 10k documents | Port | Upstream |
|---|---:|---:|
| The core's values to a C++ `BridgeFieldValue` map (`F1-bridge`) | 7 ms | – |
| … to `[String: Any]` | 11 ms | 13 ms (to `NSDictionary`, in Objective-C) |
| `Firestore.Decoder` from there to `BenchItem` | **82 ms** | 163 ms |

- **Decoding costs more than the query itself.** Reading the documents
  into a type takes 100 ms, of which the core's work is none: 7 ms copying
  values out of the core, 11 ms making Foundation values of them, and 82 ms
  decoding those, which is `FirebaseDataDecoder` boxing and casting each
  value. That's the Database's picture before `FNodeDecoder` (P5), which
  decodes from its nodes directly and is about 4× faster than decoding
  Foundation values.
- **The port already decoded twice as fast as upstream**, because its
  `[String: Any]` holds Swift values, which the decoder casts more cheaply
  than upstream's bridged `NSDictionary` and `NSNumber`.
- **`data()` was slower than upstream's**: the port converted twice (the
  core's values to the bridge's C++ map, then to Swift), where upstream's
  Objective-C writes Foundation values from the core's values at once. It
  no longer does (below).

## Decoding from the core's values

The core keeps a document's fields as nanopb structs
(`google_firestore_v1_Value`: a type tag and a union; strings, bytes and map
keys as length-prefixed bytes), in memory while the snapshot lives.
`data(as:)` now reads them in place (`FirestoreValueDecoder`), as the
Database's `FNodeDecoder` reads its nodes: numbers straight from the union,
keys compared as bytes, strings copied only into the fields that store them.
The bridge hands Swift the document's fields as opaque references, with
accessors for each kind (`include/FirestoreBridge.h`); the structs have plain
C layout, so this needs no `std::span` or non-escapable types.

It reads nulls, booleans, numbers, strings, maps and arrays in place. Every
other value (timestamps, references, geo points, blobs, vectors, the BSON
types, server timestamps not set yet), and every combination whose result
could depend on how `FirebaseDataDecoder` treats Foundation values (an
integer as a `Bool`, a double as an `Int`, a `Date`, `Data`, `URL`, `Decimal`,
`Float`), goes through `FirebaseDataDecoder` as before, one value at a time.
So it decodes as before on every platform, errors included:
`FirestoreValueDecoderTests` decodes every kind of value against 45 types,
with each server timestamp behavior and the decoder's strategies, both ways,
and expects the same values and errors.

`Benchmarks/results/55afe079-dirty-firestore-20261127-110647.jsonl`, 10k
documents, medians of 20:

| | Port before | **Port now** | Upstream |
|---|---:|---:|---:|
| `data(as: BenchItem.self)` | 99.5 ms | **17.4 ms** | 179 ms |
| Query and `data(as:)` | 159 ms | **77 ms** | 240 ms |

## Firestore's own types

Timestamps, geo points and references are read in place too, both by
`data()` and when decoded as `Timestamp`, `GeoPoint` and `DocumentReference`.
A `Date` with a custom strategy, which the default `.timestamp` is, decodes
with that strategy, in place: `.timestamp` decodes a `Timestamp` and returns
its date. Other date strategies, and blobs, vectors, the BSON types and server
timestamps not set yet, still go through `FirebaseDataDecoder` one value at a
time. `FirestoreValueDecoderTests` compares both ways with a custom date
strategy too.

F1-typed: 10k documents of a name and four of Firestore's types (a
`Timestamp`, a `Date` stored as one, a `GeoPoint`, a `DocumentReference`),
medians of 20. Before:
`Benchmarks/results/64088775-firestore-20261128-102438.jsonl`; after:
`Benchmarks/results/64088775-dirty-firestore-20261128-103242.jsonl`, on a
machine about 15% slower overall (the query took 68 ms instead of 59, for
both SDKs), so the ratios to upstream compare best:

| | Before | **Now** | Upstream (before / now) |
|---|---:|---:|---:|
| `data(as: TypedItem.self)` | 27.6 ms (0.45×) | **16.2 ms (0.23×)** | 61.9 / 70.6 ms |
| `data()` | 5.6 ms (0.60×) | **6.0 ms (0.56×)** | 9.3 / 10.8 ms |

## `data()` from the core's values

`data()` makes its `[String: Any]` the same way (`DocumentFields`): nulls,
booleans, numbers, strings, maps and arrays from the core's values in place,
and every other value converted as before, one at a time, instead of copying
the whole document into the bridge's C++ map first. `DocumentFieldsTests`
compares the result with the old conversion's, value for value and type for
type (an `NSNumber` of an integer isn't one of a double), for every kind of
value, nested ones and server timestamps included.

`Benchmarks/results/a681a605-dirty-firestore-20261128-102205.jsonl`, 10k
documents, medians of 20:

| | Port before | **Port now** | Upstream |
|---|---:|---:|---:|
| `data()` | 18 ms | **5.7 ms** | 12.7 ms |

## Writing

F2 writes F1's documents in batches that are never committed, so it measures
the SDK's work up to the core's mutation: `Firestore.Encoder` makes a
`[String: Any]`, the bridge copies that into its C++ map
(`toBridgeFieldValue`), and the core parses that into its values, with
upstream's validation and sentinels (`UserDataParser`).

The port took 2.2× upstream's time for `setData(from:)`, nearly all of it in
the bridge copy: 170 ms of 257 for 10k documents, 17 µs for ten fields. It
reflected on every value with `Mirror` (for Optionals), cast it against up to
twenty types, bridged Swift numbers to `NSNumber` while checking for real
ones, made a `String` of each `NSNumber`'s `objCType`, and bridged each nested
`NSDictionary`. It now recognizes the common types by their dynamic type
first (strings, numbers, Booleans, null, dictionaries and arrays, native and
Foundation; timestamps, geo points, references and field values) and sends
each straight to the case it reached before; the rest go through the cases as
before, Optionals detected by a protocol cast instead. `BridgeFieldValueTests`
compares every part of the result with the old conversion's (kept in the
test), for every kind of value as Swift values, as Foundation values and as
`Firestore.Encoder` makes them.

Before: `Benchmarks/results/544a47d7-dirty-firestore-20261128-104756.jsonl`;
after: `Benchmarks/results/544a47d7-dirty-firestore-20261128-105911.jsonl`.
10k documents, medians of 20:

| | Port before | **Port now** | Upstream |
|---|---:|---:|---:|
| Bridge copy | 170 ms | **17.7 ms** | – |
| `setData` (bridge copy and the core's parse) | 194 ms | **39.4 ms** | 45.8 ms |
| `setData(from:)` | 257 ms | **96.8 ms** | 117 ms |
| F2-typed `setData` | 69 ms | **16.7 ms** | 22.0 ms |
| F2-typed `setData(from:)` | 122 ms | **68.7 ms** | 56.7 ms |

### Encoding straight to the bridge's values

What was left was the encoder: 57 ms of `setData(from:)`'s 97 (upstream's
takes 71), and 49 ms for the typed documents (upstream's 31). Its containers
are `NSMutableDictionary`s of `NSNumber`s and `NSString`s, which the bridge
then reads again; and since this port's Firestore types aren't `NSObject`s, it
boxed each one (with a `Mirror`) and, when there were any, rebuilt the whole
result afterwards to take them out.

The writes that take an `Encodable` (`setData(from:)` with each option,
`WriteBatch`, `Transaction`, `addDocument(from:)`) now encode with
`FirestoreBridgeEncoder`, which makes the bridge's values directly, as the
Database's `FNodeEncoder` makes nodes. `Firestore.Encoder.encode(_:)` is API
and still makes the dictionary. The new encoder follows `FirebaseDataEncoder`
rule for rule: its strategies, the types it treats specially in its order,
`@DocumentID`, containers asked for twice, super encoders, values that encode
nothing, its errors, and its coding paths, which leave nested containers'
keys out of the paths of the values in them (a custom key strategy sees
those). An integer becomes what the bridge makes of its `NSNumber` on the
platform (on Darwin, an `Int8` is a Boolean). Its checks of each value's type
are dynamic casts, slower than encoding most values, so it remembers their
result for each type (Optionals excepted, whose result depends on the value).

`FirestoreBridgeEncoderTests` compares every part of its result with
`Firestore.Encoder`'s converted by the bridge, and errors by kind and path: for
every kind of value, every strategy, enums with associated values (nested
containers), subclasses (super encoders), property wrappers, Optionals and
`any Encodable`, and the unusual (keys and containers used twice, empty
values, top-level values that aren't documents). It also writes with every
`(from:)` method and the dictionary one, and compares what the cache stores.
It catches each of fifteen deliberate mistakes in the encoder and the
writes.

`Benchmarks/results/dca56230-dirty-firestore-20261128-115320.jsonl`, 10k
documents, medians of 20 (`F2-encode-fields` is the new encoder alone):

| | Before | **Now** | Upstream |
|---|---:|---:|---:|
| Encoding to the bridge's map | 57.7 + 17.9 ms | **31.9 ms** | – |
| `setData(from:)` | 96.8 ms | **51.5 ms** (0.44×) | 118 ms |
| F2-typed: encoding to the bridge's map | 49.7 + 5.5 ms | **19.3 ms** | – |
| F2-typed `setData(from:)` | 68.7 ms | **31.1 ms** (0.55×) | 56.3 ms |

### `Firestore.Encoder.encode(_:)`

The public encoder still makes `[String: Any]` with `FirebaseDataEncoder`;
for typed documents it took 1.6× upstream's time. Profiled:

- **The passthrough check** ran for every value the encoder boxes, each
  element of an array too: 13 dynamic casts (`FirestorePassthroughTypes`). It
  now remembers the answer for each type but Optionals, which helps the write
  encoder too.
- **Unboxing.** When a document has any of Firestore's types, the result is
  rebuilt to take the boxes out, and every value went through casts to
  `_PassthroughBox`, `NSDictionary` and `NSArray`, which try Objective-C
  bridging for each leaf: a third of the time for typed documents. Values
  are now told apart by their dynamic type first (the casts remain for what
  swift-corelibs-foundation hands back as Swift collections). Optionals in
  boxes are unwrapped by a protocol cast instead of a `Mirror`.

`Benchmarks/results/55c69941-dirty-firestore-20261130-190630.jsonl`, 10k
documents, medians of 10:

| | Before | **Now** | Upstream |
|---|---:|---:|---:|
| `Firestore.Encoder.encode` | 58.1 ms | **44.0 ms** | 71.1 ms |
| … F2-typed | 51.0 ms | **32.6 ms** | 31.3 ms |

`setData(from:)` is unchanged (53.0 and 30.6 ms here, upstream 118 and 56.8):
the write encoder already remembered each type's checks.

## Importers without C++ interop

`FirebaseFirestore` imports its C++ wrapper internally and is built with
library evolution, so apps that import it don't need C++ interoperability.
Library evolution changes how code outside the module reaches its types, not
the module's own code. F1 and F2, two runs each against the commit before:
within run-to-run noise, except perhaps `F1-query`, 62–63 ms against
59–61 ms (about 3%).

## Open

- **The core's parse** of the bridge's values (`UserDataParser`) is most of
  what's left of `setData(from:)`: about 20 of its 51 ms.
