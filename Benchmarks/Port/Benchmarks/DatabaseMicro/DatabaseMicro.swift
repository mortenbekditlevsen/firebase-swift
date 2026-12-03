// Copyright 2026 Google LLC
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//      http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

// The value paths without a network, on 10k BenchItems (about 3 MB of JSON):
//
//   swift package --package-path Benchmarks/Port benchmark

import Benchmark
import BenchmarkScenarios
@_spi(Benchmarking) import FirebaseDatabase
import Foundation

let benchmarks: @Sendable () -> Void = {
  let items = Fixtures.items(count: 10_000)
  let json = try! Fixtures.json(items)
  // As the server and the cache send it: keys in order, so no sorting.
  let sortedJSON: Data = {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    return try! encoder.encode(items)
  }()
  let node = try! DatabaseBenchmarking.parseNode(json)
  let foundationValue = try! JSONSerialization.jsonObject(with: json)
  // As apps write: Swift dictionaries of Swift values.
  let swiftValue: [String: Any] = items.mapValues { $0.firebaseValue }

  Benchmark.defaultConfiguration = .init(
    metrics: [.wallClock, .cpuTotal, .mallocCountTotal, .peakMemoryResident],
    maxDuration: .seconds(5),
    maxIterations: 50
  )

  // Inbound: what happens to a server payload before the sync tree has it.
  Benchmark("parse: JSON bytes -> node (FJSONScanner)") { benchmark in
    for _ in benchmark.scaledIterations {
      blackHole(try DatabaseBenchmarking.parseNode(json))
    }
  }

  Benchmark("parse: JSON bytes, keys in order -> node (FJSONScanner)") { benchmark in
    for _ in benchmark.scaledIterations {
      blackHole(try DatabaseBenchmarking.parseNode(sortedJSON))
    }
  }

  Benchmark("parse: JSON bytes -> node (JSONSerialization + nodeFrom)") { benchmark in
    for _ in benchmark.scaledIterations {
      blackHole(try DatabaseBenchmarking.parseNodeWithJSONSerialization(json))
    }
  }

  Benchmark("parse: JSONSerialization only") { benchmark in
    for _ in benchmark.scaledIterations {
      blackHole(try JSONSerialization.jsonObject(with: json))
    }
  }

  Benchmark("build: Foundation value -> node (nodeFrom)") { benchmark in
    for _ in benchmark.scaledIterations {
      blackHole(DatabaseBenchmarking.node(from: foundationValue))
    }
  }

  Benchmark("build: Swift values -> node (nodeFrom)") { benchmark in
    for _ in benchmark.scaledIterations {
      blackHole(DatabaseBenchmarking.node(from: swiftValue))
    }
  }

  // Reading: what `snapshot.value` and `snapshot.data(as:)` do.
  Benchmark("read: node -> Foundation value (val)") { benchmark in
    for _ in benchmark.scaledIterations {
      blackHole(DatabaseBenchmarking.value(of: node))
    }
  }

  Benchmark("decode: node -> [String: BenchItem] (FNodeDecoder)") { benchmark in
    for _ in benchmark.scaledIterations {
      blackHole(try DatabaseBenchmarking.decode([String: BenchItem].self, from: node))
    }
  }

  Benchmark("decode: node -> [String: BenchItem] (val + FirebaseDataDecoder)") { benchmark in
    for _ in benchmark.scaledIterations {
      blackHole(try DatabaseBenchmarking.decodeFoundationValue([String: BenchItem].self, from: node))
    }
  }

  Benchmark("decode reference: JSON bytes -> [String: BenchItem] (JSONDecoder)") { benchmark in
    for _ in benchmark.scaledIterations {
      blackHole(try JSONDecoder().decode([String: BenchItem].self, from: json))
    }
  }

  // Outbound: what a write does before the socket.
  Benchmark("encode: [String: BenchItem] -> node (FNodeEncoder)") { benchmark in
    for _ in benchmark.scaledIterations {
      blackHole(try DatabaseBenchmarking.encode(items))
    }
  }

  Benchmark("encode: [String: BenchItem] -> node (FirebaseDataEncoder + nodeFrom)") { benchmark in
    for _ in benchmark.scaledIterations {
      blackHole(try DatabaseBenchmarking.encodeFoundationValue(items))
    }
  }

  Benchmark("serialize: node -> JSON bytes (FJSONWriter)") { benchmark in
    for _ in benchmark.scaledIterations {
      blackHole(try DatabaseBenchmarking.serialize(node))
    }
  }

  Benchmark("serialize: node -> JSON bytes (val(forExport:) + JSONSerialization)") { benchmark in
    for _ in benchmark.scaledIterations {
      blackHole(try DatabaseBenchmarking.serializeWithJSONSerialization(node))
    }
  }

  // Ordering: sorting children by key, which node building does per level.
  let keys = items.keys.shuffled()
  // Listening with cached data: the hashes a listen sends, again on every reconnect.
  Benchmark("listen hash: simple (dataHash)") { benchmark in
    for _ in benchmark.scaledIterations {
      blackHole(DatabaseBenchmarking.dataHash(of: node))
    }
  }

  Benchmark("listen hash: simple, first time (parse + hash)") { benchmark in
    for _ in benchmark.scaledIterations {
      blackHole(try DatabaseBenchmarking.parseAndHash(json))
    }
  }

  // A server update to one item, then the next listen's hash.
  let firstKey = items.keys.sorted()[0]
  Benchmark("listen hash: simple, after one item changed") { benchmark in
    var value = 0
    for _ in benchmark.scaledIterations {
      value += 1
      let updated = DatabaseBenchmarking.updating(node, at: "\(firstKey)/score", to: value)
      blackHole(DatabaseBenchmarking.dataHash(of: updated))
    }
  }

  Benchmark("listen hash: compound (FCompoundHash)") { benchmark in
    for _ in benchmark.scaledIterations {
      blackHole(DatabaseBenchmarking.compoundHashCount(of: node))
    }
  }

  // As a listen gets it: the same data again (another listen of it, or a
  // reconnect) reuses the last one.
  Benchmark("listen hash: compound, same data again") { benchmark in
    for _ in benchmark.scaledIterations {
      blackHole(DatabaseBenchmarking.listenCompoundHashCount(of: node))
    }
  }

  Benchmark("listen hash: compound, ranges between children, computed") { benchmark in
    for _ in benchmark.scaledIterations {
      blackHole(DatabaseBenchmarking.compoundHashByChildrenCount(of: node))
    }
  }

  // A server update to one item, then the next listen's size estimate and
  // compound hash: only the changed item's range is hashed again. (A random
  // value: each sample starts the closure again, so a counter in it would
  // make the same tree, whose hashes are remembered.)
  Benchmark("listen hash: size and compound, after one item changed") { benchmark in
    for _ in benchmark.scaledIterations {
      let value = Int.random(in: 0 ..< 1 << 40)
      let updated = DatabaseBenchmarking.updating(node, at: "\(firstKey)/score", to: value)
      blackHole(DatabaseBenchmarking.listenHashes(of: updated))
    }
  }

  Benchmark("listen hash: size estimate") { benchmark in
    for _ in benchmark.scaledIterations {
      blackHole(DatabaseBenchmarking.estimatedSize(of: node))
    }
  }

  // Writing: S4b's 5k pending writes, acknowledged oldest first.
  Benchmark("write tree: add and acknowledge 5k writes") { benchmark in
    for _ in benchmark.scaledIterations {
      blackHole(DatabaseBenchmarking.writeTreeAddAndRemove(count: 5_000))
    }
  }

  Benchmark("sort: 10k push-ID-like keys (compareKey)") { benchmark in
    for _ in benchmark.scaledIterations {
      blackHole(DatabaseBenchmarking.sortKeys(keys))
    }
  }
}
