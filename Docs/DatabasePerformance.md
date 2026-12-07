# Realtime Database: performance

How the Swift port of Realtime Database compares with upstream's
(firebase-ios-sdk 13.2.0; 13.1.1 for the phases before), and how it got
there. The benchmarks are in [Benchmarks/](../Benchmarks/README.md) and the
raw results in `Benchmarks/results/`.

## How it's measured

The scenarios run against the Database emulator on the same Mac (Apple M5,
18 cores, macOS 27), over loopback. The port and upstream take turns. The
emulator does the server's work for both, so its time is in every number.
Compare the targets with each other, not the absolute times. The numbers are
medians of 10 runs (5 for the earlier phases). Upstream ran with main-queue
and with background-queue callbacks; the table shows the faster of the two.

| ID | Scenario |
|---|---|
| S1 | Load 10k children (about 2.4 MB) on a new connection |
| S2 | 10k child-added events (100 merges of 100) |
| S3 | S1, then decoding into `[String: BenchItem]` |
| S4a | 2k writes, each awaited |
| S4b | 5k writes at once |
| S5 | Read the 10k children from the offline cache, in a new process |
| S6 | 50 concurrent transactions on one counter |

## Where it ended up

`Benchmarks/results/14f332ee-upstream-13.2.0.jsonl`, against upstream 13.2.0.
Each target ran twice, in turns (upstream, port, upstream, port), each turn
on its own paths; the table has the second turns, as the emulator speeds up
while it runs:

| Scenario | Port before | **Port now** | Upstream | Now vs upstream | Peak MB: before → now (upstream) |
|---|---:|---:|---:|---:|---:|
| S1 | 596 ms | **51 ms** | 184 ms | 3.6× faster | 367 → **73** (62) |
| S2 | 9815 ms | **156 ms** | 392 ms | 2.5× faster | 260 → **45** (46) |
| S3 | 850 ms | **73 ms** | 287 ms | 3.9× faster | 402 → **72** (68) |
| S3, the decode step alone | ≈ 300 ms | **24 ms** | 104 ms | 4.4× faster | |
| S4a | 453 ms | **237 ms** | 340 ms | 1.4× faster | 18 → 20 (19) |
| S4b | 1255 ms | **226 ms** | 7407 ms | 33× faster | 280 → **74** (67) |
| S5 | 409 ms | **41 ms** | 417 ms | 10× faster | 254 → **43** (69) |
| S6 | 5.7 ms | **2.1 ms** | 4.3 ms | 2.0× faster | 18 → 20 (19) |

"Before" is the baseline (`27d7dc8b-baseline.jsonl`); upstream is the faster
of its main-queue and background-queue callbacks. The port also uses less CPU
than upstream: S1 40 ms against 177, S2 236 against 499, S3 77 against 319,
S4a 114 against 240, S4b 387 against 8541.

Memory is about level with upstream: S1 peaks at 12 MB more, S4b at 7 MB
more and S3 at 4 MB more; S2 is level and S5 26 MB lower.

P8 ended at 598 ms for S4b (`12ed91a4-p8-final.jsonl`, against upstream
13.1.1); the hashes and writes and the pending writes' index, below, made the
rest. The others moved less (S2 174 → 156 ms, S4a 269 → 237).

## Since P8: hashes and writes

`Benchmarks/results/816d2dd3-hashes-writes-ab-*.jsonl`, measured A/B: the
builds before and after took turns in one emulator session, so both saw the
same machine load (Spotlight indexing made back-to-back runs incomparable).

| Scenario | Before (wall / CPU ms) | After (wall / CPU ms) |
|---|---:|---:|
| S4a | 278 / 143 | 247 / 125 |
| S4b | 646 / 1303 | **288 / 506** |
| S1, S2, S3, S5, S6 | | unchanged |

Micro-benchmarks for 10k items (p50):

| Step | Before | Now |
|---|---:|---:|
| A listen's compound hash of cached data | 853 ms | 28 ms |
| A listen's simple hash (`dataHash`) | 305 ms | 57 ms |
| Write tree: 5k sibling writes, acknowledged oldest first | 463 ms | 45 ms |
| Node from Swift values (writes) | 120 ms | 77 ms |
| Node from Foundation values | 213 ms | 192 ms |

- **Listen hashes.** A listen on cached data sends both hashes (above 1 kB),
  computed on the Database actor, again on every reconnect, so resuming a
  listen on S1's data held the actor for over a second.
  - Each number was formatted with 8 `String(format:)` calls via
    `NSNumber`; now it's formatted from the double's bits.
  - The compound hash asked for its range's length in characters after
    every leaf, which counts the whole string: quadratic. Now it uses UTF-8
    bytes. That only moves where ranges end (upstream counts UTF-16 units),
    which the client chooses.
  - SHA-1 reads the string's bytes in place, and strings needing no
    escaping skip `replacingOccurrences`.
- **Writes of Swift values.** `nodeFrom` cast every value to `NSNumber` and
  other bridged types, whose conformance lookups were S4b's largest cost. It
  now recognizes `String`, `Int`, `Int64`, `Double` and `Bool` by their
  exact type first, and skips validating a priority there isn't.
- **Acknowledging writes.** Removing a write checked every other pending
  write for overlap, as upstream: quadratic in pending writes. Reading the
  records in place brought 5k writes to 120 ms; see the next section for
  the rest.

## Pending writes

Two parts of a write cost O(pending writes), so a burst of writes was
quadratic, as upstream's are:

- **Acknowledging a write** compared it with every other pending one, to
  find whether a newer write shadows it or it overlaps others.
  `FWriteIndex` keeps the visible writes in a tree of paths, where each node
  counts the writes at or below it and lists the writes covering it (an
  overwrite there, or a merge's child), so both questions walk only the
  write's path. Acknowledged writes leave a gap in the list until enough
  gather to compact it, so removing the oldest doesn't move the rest.
  `FWriteTreeIndexTests` runs upstream's loop beside it on random writes,
  merges and acknowledgements.
- **Every `set`** computed the existing data at its path, layering every
  pending write, to resolve server values; only an increment needs it.
  `LazyExistingValueProvider` computes it when one does, with the same
  result.

The micro-benchmark (5k sibling writes, acknowledged oldest first) went from
118 to 45 ms, and grows linearly: 98 ms for 10k, 203 ms for 20k.
`Benchmarks/results/e7f8fd85-pending-writes-ab-*.jsonl`, measured A/B as
above (medians of 10):

| Scenario | Before (wall / CPU ms) | After (wall / CPU ms) |
|---|---:|---:|
| S4a | 287 / 124 | 277 / 122 |
| S4b | 293 / 510 | **252 / 458** |

A profile of S4b no longer shows the write tree; the rest is the
connection and the emulator. The first try kept the write list as a
computed property, which copied every pending write on each `set`: S4b
then took 417 ms. The micro-benchmark doesn't call `set`, so only the
scenario showed it.

## Cached data hashes

Children nodes keep their data hash once computed, as a 20-byte SHA-1
digest, in one box with the node's priority (`NodeExtras`). Nodes are
immutable values, so nothing needs clearing: a change makes new nodes on the
path to the root, which start without a hash, and unchanged subtrees keep
theirs. Leaves aren't cached: one SHA-1 of a short string each, and a box
per leaf would cost the most memory.

For the 10k items (micro-benchmarks, p50; memory from the allocator):

| | Before | Now |
|---|---:|---:|
| Hash again, unchanged | 60 ms | 0.2 µs |
| Hash after one item changed | 59 ms | 2.5 ms |
| First hash (parse + hash) | 88 ms | 71 ms |
| Parse | 27 ms | 28 ms |
| Tree, parsed and hashed | 11.6 MB | 12.8 MB (+11%) |
| Tree written from Swift values | 18.5 MB | 11.5 MB |

- The 11% is one 64-byte box per children node (about 20k here); nodes
  stay 40 bytes.
- A parent's hash input is now bytes, with the children's digests appended
  in base 64, so even the first hash is faster.
- Written trees shrank because an empty priority no longer gets a box
  (it equals none): every written leaf had one.
- A listen on large data still computed the compound hash (29 ms here),
  which can't be cached per node: upstream's ranges depend on the whole tree.
  It's now remembered per tree, and after a change only the changed range is
  hashed again (below).

An earlier version kept a `String` per hash and a pointer in every node: 48
bytes per node and +23% for the same tree, for the same speed.

## Linux

`Benchmarks/run-linux.sh` (a `swift:6.2` container with 8 cores, the emulator
inside it); `Benchmarks/results/816d2dd3-linux.jsonl` before the changes
above, `816d2dd3-hashes-writes-linux.jsonl` after, and
`139795f8-20261203-071937-linux.jsonl` with everything since (the casts
below, the pending writes' index). The Mac column is the same run on the
host, `139795f8-20261203-082026.jsonl`:

| Scenario | Before (wall / CPU ms) | After (wall / CPU ms) | Now (wall / CPU ms) | Peak MB | Mac now (wall / CPU ms) |
|---|---:|---:|---:|---:|---:|
| S1 | 76 / 49 | 78 / 52 | 81 / 55 | 122 | 48 / 36 |
| S2 | 177 / 202 | 198 / 213 | 211 / 227 | 68 | 205 / 255 |
| S3 (decode) | 109 / 100 (27) | 119 / 111 (32) | 113 / 109 (29) | 116 | 71 / 71 (23) |
| S4a | 532 / 239 | 524 / 225 | 565 / 208 | 42 | 339 / 117 |
| S4b | 1083 / 1530 | 725 / 1048 | **447 / 533** | 106 | 283 / 417 |
| S5 | 49 / 46 | 48 / 47 | 48 / 46 | 64 | 53 / 88 |
| S6 | 2.9 / 2.7 | 2.7 / 2.8 | 2.8 / 2.7 | 41 | 3.0 / 2.5 |

The emulator shares the container's 8 cores, so wall times aren't comparable
with the Mac's. Linux takes about 1.5× the Mac's CPU where a scenario
allocates most (S1, S3; S4a 1.8×), and S4b is now within that, at 1.3×; it
had been about twice. Peak memory is 1.3 to 2× the Mac's, as glibc's
allocator keeps more.

### S4b's CPU on Linux

S4b had used about 1.4× the Mac's CPU on Linux (714 ms against 506, in a
`swift:6.2` container on the same Mac). Profiled with `perf`, 30% of it was
`swift_dynamicCast`, nearly all of that casting Swift dictionaries to
Foundation classes: `val as? NSNull` and `value as? NSNumber` in building a
written value's node, and the `NSNumber` and number cases before the
dictionary case in `FJSONWriter`. Such a cast can't succeed, but tries the
bridge first, and swift-corelibs-foundation's bridge copies the whole
dictionary into an `NSDictionary` of boxed values (on Darwin, the bridge is
lazy). Another 10% was key validation's `rangeOfCharacter(from:)` with a
`CharacterSet`, which goes through CoreFoundation there.

- Swift arrays and dictionaries are recognized by a marker protocol, which a
  cast never bridges for, and skip the casts to `NSNull` and `NSNumber`;
  `FJSONWriter` checks for collections before numbers.
- Keys and paths are checked by their UTF-8 bytes (the invalid characters
  are all ASCII, which UTF-8 only has where the string has them).

S4b, medians, 5 iterations on Linux, 4 rounds of 5 in turns on the Mac:

| | Before (CPU ms) | After (CPU ms) |
|---|---:|---:|
| Linux | 714 | **484** |
| Mac | 567 | **527** |

`swift_dynamicCast` no longer shows in the Linux profile; what's left is the
write tree's own work (`FImmutableTree.setTree`, `FWriteTree.removeWriteId`),
as on the Mac.

## What made the difference

Port medians by phase, in ms:

| Phase | S1 | S2 | S3 | S4a | S4b | S5 | S6 | S1 peak MB |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| Baseline | 596 | 9815 | 850 | 453 | 1255 | 409 | 5.7 | 367 |
| P0/P1 quick fixes | 366 | 475 | 622 | | | | | 337 |
| P1 transport | 304 | 468 | 542 | 379 | 1040 | 411 | 2.4 | 341 |
| P2 connection | 290 | 472 | 542 | 385 | 995 | 408 | 2.3 | 271 |
| P3 async API | 295 | 472 | 602 | 384 | 738 | 400 | 2.4 | 270 |
| P4 byte-level JSON | 71 | 176 | 324 | 290 | 654 | 378 | 2.6 | 224 |
| P5 node Codable | 63 | 203 | 95 | 362 | 774 | 407 | 2.6* | 224 |
| P6 persistence on Span | 65 | 224 | 100 | 396 | 738 | 72 | 2.6 | 222 |
| P8 compact children | 47 | 239 | 71 | 463 | 857 | 56 | 3.0 | 66 |
| P8 final | 49 | 174 | 75 | 269 | 598 | 44 | 2.3 | 69 |

\* From the rerun; the first P5 run measured 15.8 ms on a busy emulator.

S2 and S4a also move with the machine's load. Upstream's own S4a varied
between 330 and 400 ms over these runs. So read those columns by their
trend, not by single steps.

By size of effect:

1. **Child updates (P0):**
   - `FTree.updateChild` didn't write a new child back to its parent, so each
     merge walked further. Fixing it took S2 from 9.8 s to 0.47 s.
   - In the same step, log messages became lazy (`@autoclosure`) and child
     lookups use the B-tree instead of a linear search.
2. **Bytes straight to nodes, and back (P4):**
   - A byte-level JSON scanner (`FJSONScanner`, over `Span`) builds nodes
     directly. Before, messages went bytes → `String` → `Data` →
     JSONSerialization → Foundation tree → nodes.
   - Only a message's data part is read as nodes; the envelope around it is
     small Foundation values.
   - `FJSONWriter` writes nodes without `val()`.
   - Keys cache whether they're integers, instead of parsing themselves on
     every comparison (a 3.5× faster sort).
   - S1 went from 295 to 71 ms.
3. **Codable from and to nodes (P5):** `FNodeDecoder` and `FNodeEncoder`
   work on nodes directly, instead of through `val()` and
   `FirebaseDataDecoder` (or `FirebaseDataEncoder` and `nodeFrom`). S3's
   decode went from about 255 to 23 ms.
4. **The cache on Span (P6):**
   - LevelDB lends its keys and values in place.
   - One pass over a path's keys builds the node.
   - Leaves are written from the node.
   - S5 went from 407 to 44 ms.
5. **Compact children (P8):**
   - A node's children were a `SortedDictionary`. In release builds, its
     B-tree nodes reserve room for 16 entries, in three allocations. In debug
     builds they reserve 5, which is why debug measurements didn't show it.
     10k small objects took 162 MB.
   - `FChildren` keeps up to 32 children in a sorted array that fits them,
     as upstream's and Android's array-backed dictionaries do, and larger
     ones in the B-tree.
   - With the unused cached-hash field removed from nodes (64 → 48 bytes),
     the same data takes 10.5 MB. S1's peak went from 222 to 66 MB, and
     loading got faster too.
6. **Sending without a task switch (P8):** NIO channels take writes from any
   thread in order, so the actor writes to the channel directly instead of
   through an outbox task and NIO's async writer. This was the one scenario
   upstream still won. S4a went from 400–470 ms to 380–400 ms, on a loaded
   machine, then to 269 ms in the final run (upstream: 340).
7. **Smaller things (P8):**
   - `FIndexedNode` works out its order once instead of on every access.
   - Children are sorted with a stable sort instead of a sort over
   `enumerated()`.
   - Key comparisons read the bytes in place.
   - Parsing the micro-benchmark's 10k objects went from 49 to 28 ms.

Micro-benchmarks for 10k items, without a network (p50; before → now):

| Step | Before | Now | For reference |
|---|---:|---:|---|
| Parse JSON to a node | 251 ms | 28 ms | JSONSerialization alone: 13 ms, making no node |
| Decode a node to `[String: BenchItem]` | 267 ms | 24 ms | JSONDecoder from the bytes: 28 ms |
| Encode `[String: BenchItem]` to a node | 259 ms | 59 ms | |
| Serialize a node to JSON | 188 ms | 18 ms | |
| Sort 10k keys | 16 ms | 4.5 ms | |

## Lessons

- **S1's apparent P3 regression** came from the benchmark itself. Each
  client's teardown overlapped the next one's load on the shared actor. The
  runner now pauses between iterations, unmeasured.
- **Memory has to be measured in release builds.** swift-collections sizes
  its B-tree nodes differently in debug builds, which hid the biggest memory
  cost for six phases.
- **Unsorted input is the slow path.** Upstream's server sends keys in
  order, so loads skip the sort. The micro-benchmark's `JSONEncoder` fixture
  doesn't, so it overstates sorting.

## The compound hash

A listen on more than 1 kB of cached data sends a compound hash as well
(ranges of the data, each hashed, so the server can send just the ranges that
differ), after estimating the data's size to decide whether to. Both walk
the whole tree, on the Database actor, for every listen of the data and for
every listen on a reconnect. The compound hash can't be cached per node, as
its ranges depend on the whole tree.

- **Built as bytes.** The ranges were `String`s, whose appends keep their
  UTF-8 bookkeeping up to date: a third of the time. They're `[UInt8]` now,
  with strings escaped in one pass (most copied whole), numbers written as
  hex digits directly, and children walked without a closure per node. The
  size estimate counts keys in UTF-8 bytes instead of characters (grapheme
  breaking); like the range lengths, it only moves where ranges end, which
  the client chooses. `FCompoundHashAsBeforeTests` compares the hashes with
  the old builder's (kept in the test) for random trees, ending ranges
  anywhere from every leaf to every 200 bytes.
- **Remembered.** It's a function of the data, and a listen sends the data
  hash too, which is cached in the nodes: the last 8 trees' size estimates
  and compound hashes are kept by their data hash, so the same data again
  (another listen of it, a reconnect) costs a lookup.

Micro-benchmarks, 10k items, p50:

| | Before | Now |
|---|---:|---:|
| Compound hash, computed | 30 ms | **18 ms** |
| Compound hash, the same data again | 30 ms | **42 ns** |
| Size estimate, computed | 4.2 ms | **3.3 ms** |

### After a change

The two above help only for the same data. After any change, the compound
hash was computed whole, and the size estimate too: upstream's ranges end
where they've grown past a length, so a change moves every end after it.

- **Ranges end between children.** The client chooses where ranges end; the
  server hashes its data between the same posts. For a node with at least as
  many children as upstream's split would make ranges, ranges now end after a
  child whose key's hash (FNV-1a, mixed) has its low bits set: about one in
  a power of two of children, for between upstream's estimate of ranges and
  twice that. A change only touches its own range. A few big children still
  get upstream's ranges.
- **Ranges remembered by what's in them:** the keys and the children's data
  hashes, which the nodes cache. After a change only the changed range is
  hashed again; the last 4096 ranges are kept.
- **Size estimates are cached in the nodes,** as data hashes are, so after a
  change only the nodes on its path are estimated again.

A range that ends between children has the bytes upstream's builder makes
when it ends one there: `FCompoundHashRangesTests` compares them for random
trees, and checks that a change touches one range. Against the emulator,
`aReconnectedListenGetsOnlyTheChangedRange` changes two of 2000 items while a
listener is offline: on reconnecting, it receives 9.3 KB (7.6 KB for one),
against 87 KB for all of it.

A node's priority goes before the first key that sorts after `.priority`;
when none does (push IDs start with "-"), the hash leaves it out, as
upstream's does, and so do the server's updates. Applying the update for the
last range deleted it, with upstream's ranges too: now a priority in no range
is kept. The emulator test also runs with a priority, before and after every
key; one of the items it changes is the last.

Micro-benchmarks, 10k items, p50:

| | Before | Now |
|---|---:|---:|
| A listen's size estimate and compound hash, after one item changed | ≈ 21 ms | **2.7 ms** |
| … with the data hash, which every listen computes | ≈ 24 ms | **5.3 ms** |
| Compound hash, ranges between children, computed whole | – | 15 ms |

(The data hash after a change, 2.5 ms, hashes every child's cached hash, as
upstream does.) "Before" is the size estimate (3.3 ms) and the compound hash
(18 ms) computed whole.

## The encoder's allocations

`FNodeEncoder` was 4× faster than `FirebaseDataEncoder` and `nodeFrom`, but
made more allocations: 59 for each of the micro-benchmark's items.

- **Paths only for errors.** Making the node built a coding path for every
  child, in case it was invalid. A failure now gathers its path as it's
  thrown up through the containers (typed throws), and a float's path is
  built only when it can't be encoded. `FCodingKey` (a `String` and an
  `Int?`, 25 bytes) didn't fit in an `any CodingKey` and was boxed each time;
  it's an enum now, which does.
- **The encoder is its value's slot**, instead of allocating one.
- **Room reserved:** 8 children for an object (10 took four allocations,
  growing), 4 elements for an array, the exact count for a dictionary's
  object and for an array's children.
- **Children arrays aren't copied for a little spare room.** `FChildren` made
  an exact-size copy whenever an array had room to spare, which a reserved
  array usually has, from malloc's rounding. It now copies when more than a
  quarter is spare (builders that append can have twice the room). Parsing
  benefits too.

`FNodeEncoderTests` now also checks the paths in errors, from both phases.

Micro-benchmarks, 10k items, p50:

| | Before | Now |
|---|---:|---:|
| Encode `[String: BenchItem]` to a node | 55 ms, 590K allocations | **37 ms, 170K** |
| … `FirebaseDataEncoder` and `nodeFrom` | 278 ms, 441K | 284 ms, 431K |
| Decode a node to `[String: BenchItem]` | 24 ms, 280K | 24 ms, **250K** |
| Parse JSON to a node | 30 ms, 131K | 28 ms, **121K** |

What's left is mostly what `Encodable` needs: an encoder and a container for
each nested value, and the tree of encoded values, which super encoders and
containers filled after they're placed need.

## Parsing, with keys in order

Parsing the micro-benchmark's JSON took 2× as long as JSONSerialization
alone. Profiled, almost half of it was sorting: the fixture comes from
`JSONEncoder`, whose keys are in hash order, while the server and the cache
send them in order, which the scanner checks and then doesn't sort. A new
micro-benchmark parses the same items with their keys in order (10k items,
p50):

| | Time | Allocations |
|---|---:|---:|
| Keys in order (as the server sends them) | **14 ms** | 121K |
| Keys in hash order (the fixture) | 26 ms | 121K |
| JSONSerialization alone | 11 ms | 64K |

With keys in order, parsing is 1.3× JSONSerialization, building the nodes
included, so it's no longer on the list.

## On a device

On loopback, the three transports on Apple platforms are about as fast as
each other. What sets them apart is backgrounding and network changes, which
the background probe
([Benchmarks/BackgroundProbe.swiftpm](../Benchmarks/BackgroundProbe.swiftpm/README.md))
measures on a phone. On each return to the foreground, and on each network
change, it writes a value over REST and times how long the connection takes
to deliver it. The run here is from an iPhone on 4 and 5 December 2026, over
Wi-Fi and cellular, against a real database: 70 tests, 1–3 per transport and
scenario. (The log isn't in the repository.)

Returning to the foreground, all three delivered every change, and none
reported a disconnect while the app was open. A connection that died in the
background was noticed on the return and replaced in about 100 ms, so
upstream's dead-but-connected problem (#14188, #13877, #13855) didn't show.

| Back in the foreground after | NIO (POSIX) | Network.framework | URLSession |
|---|---:|---:|---:|
| 30 s | 359 ms | 361 ms | 367 ms |
| 30 s, Low Power Mode | 366 ms | 369 ms | 365 ms |
| 10 min, screen off | 428 ms | 379 ms | 353 ms |
| 5 min | 374 ms | 356 ms | 901 ms |
| 30 min | 428 ms | 355 ms | 356 ms |
| 8.7 hours (overnight) | | 400 ms | |

Network changes with the app open are where NIO on POSIX sockets fell
behind. A socket stays on the interface it was opened on, and nothing tells
it the interface went away. Network.framework and URLSession end such a
connection themselves.

| | NIO (POSIX) | Network.framework | URLSession |
|---|---|---|---|
| Wi-Fi turned off (to cellular) | nothing after 20 s, still "connected" | 907 ms | 969 ms |
| Wi-Fi turned on (from cellular) | 190–620 ms | 170–550 ms | 170–510 ms |
| Airplane mode on: disconnect noticed | 15.6 s | 0.1 s | 0–0.7 s |
| Airplane mode off: connected again | ~1 s | ~3 s | ~2 s |

The 15.6 seconds were the connection check after a path change (10 s
without an answer) plus swift-nio-ssl's wait for the server's `close_notify`
when closing (5 s). Twice, NIO started a few seconds after Wi-Fi came back
didn't connect in 10–14 seconds. That couldn't be pinned down from the log.

What changed:
- **Network.framework (`NIOTSDatabaseTransport`) is the default on iOS, tvOS
  and visionOS.** NIO stays the default on macOS, Linux and Android.
- **A lost network replaces the connection at once.** When the path becomes
  unusable, or the interface the previous path preferred is gone (Wi-Fi
  turned off), the connection, or the attempt, is closed without waiting for
  the check. When the network comes back, an attempt still running (made
  while offline) starts over. Other path changes still check the connection,
  and leave an attempt alone: paths change every second or two as a network
  comes up, which would keep restarting a slow handshake.
- **NIO waits at most a second for `close_notify`** (its default TLS
  configuration's `shutdownTimeout`) when closing a connection, so a dead
  connection is reported after one second instead of five.

A second run, on 7 December, had the changes except the restart when the
network comes back. NIO kept up, except on coming back:

| | NIO before | NIO after | Network.framework | URLSession |
|---|---|---|---|---|
| Wi-Fi turned off: disconnect noticed | not in 20 s | 0.7 s | 0.2 s | 0.4 s |
| Airplane mode on: disconnect noticed | 15.6 s | 1.2 s | 0.1 s | 0.01 s |
| Airplane mode off: connected again | ~1 s | 11 s | 3 s | 1 s |

The 11 seconds were most likely an attempt made while offline, which path
changes didn't interrupt. With the restart when the network comes back, a
third run (one test) had NIO connected again 5 seconds after Wi-Fi
returned, and disconnected as soon as the path went offline.
