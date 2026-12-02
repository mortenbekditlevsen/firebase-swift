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

@testable import FirebaseDatabase
import Foundation
import Testing

/// FCompoundHash against the builder it replaced (below, as it was, building
/// a String): the same ranges and hashes for random trees, wherever the
/// ranges end.
struct FCompoundHashAsBeforeTests {
    @Test(arguments: [0, 1, 10, 50, 200])
    func sameHashesForEveryRangeLength(threshold: Int) {
        var random = SeededRandom(seed: 0xC0FF_EE00 + UInt64(threshold))
        for _ in 0 ..< 300 {
            let node = FSnapshotUtilities.nodeFrom(randomJSON(depth: 0, using: &random))
            let now = FCompoundHash.fromNode(node: node) { builder in
                builder.currentHashLength > threshold && builder.currentKey != ".priority"
            }
            let before = hashBefore(node) { builder in
                builder.currentHashLength > threshold && builder.currentPath.getBack() != ".priority"
            }
            #expect(now.hashes == before.hashes, "\(node.val())")
            #expect(now.posts.map(\.description) == before.posts.map(\.description), "\(node.val())")
        }
    }

    @Test func sameHashesWithTheDefaultSplit() {
        var random = SeededRandom(seed: 0xFACE)
        for _ in 0 ..< 300 {
            let node = FSnapshotUtilities.nodeFrom(randomJSON(depth: 0, using: &random))
            let threshold = max(512, Int(sqrt(Double(FSnapshotUtilities.estimateSerializedNodeSize(node) * 100))))
            let before = hashBefore(node) { builder in
                builder.currentHashLength > threshold && builder.currentPath.getBack() != ".priority"
            }
            #expect(FCompoundHash.fromNode(node: node).hashes == before.hashes, "\(node.val())")
        }
    }

    private func hashBefore(_ node: FNode, split: @escaping (BuilderBefore) -> Bool) -> (posts: [FPath], hashes: [String]) {
        guard !node.isEmpty else { return ([], [""]) }
        let builder = BuilderBefore(splitStrategy: split)
        processBefore(node, builder: builder)
        builder.finishHashing()
        return (builder.currentPaths, builder.currentHashes)
    }

    private func processBefore(_ node: FNode, builder: BuilderBefore) {
        switch node.type {
        case .empty:
            ()
        case .leaf:
            builder.processLeaf(leafNode: node)
        case .children:
            node.enumerateChildrenAndPriority { key, node, _ in
                builder.startChild(key: key)
                self.processBefore(node, builder: builder)
                builder.endChild()
            }
        }
    }
}

/// Listens get the compound hash and size estimate remembered for the same
/// data: the same as computed, and computed again once the data changes.
struct FCompoundHashRememberedTests {
    private func computed(_ node: FNode) -> FCompoundHash {
        let size = FSnapshotUtilities.estimateSerializedNodeSize(node)
        return FCompoundHash.byChildren(node, estimatedSize: size, remembering: false)
            ?? FCompoundHash.fromNode(node: node, splitStrategy: FCompoundHash.simpleSizeSplitStrategy(for: node))
    }

    @Test func theSameAsComputedAndFollowingChanges() {
        var random = SeededRandom(seed: 0xCAC4E)
        var nodes: [FNode] = []
        for _ in 0 ..< 200 {
            let node = FSnapshotUtilities.nodeFrom(randomJSON(depth: 0, using: &random))
            nodes.append(node)
            // Twice: computed, then remembered.
            for _ in 0 ..< 2 {
                #expect(FCompoundHash.fromNode(node: node).hashes == computed(node).hashes)
                #expect(FCompoundHash.estimatedSize(of: node) == FSnapshotUtilities.estimateSerializedNodeSize(node))
            }
        }
        // Older ones again, after the most recent were remembered instead.
        for node in nodes.prefix(20) {
            #expect(FCompoundHash.fromNode(node: node).hashes == computed(node).hashes)
        }
    }

    @Test func aChangedValueIsHashedAgain() {
        let node = FSnapshotUtilities.nodeFrom(["a": ["x": 1, "y": "text"], "b": 2])
        let first = FCompoundHash.fromNode(node: node)
        let changed = node.updateChild(FPath(with: "a/x"), withNewChild: FSnapshotUtilities.nodeFrom(3))
        #expect(FCompoundHash.fromNode(node: changed).hashes == computed(changed).hashes)
        #expect(FCompoundHash.fromNode(node: changed).hashes != first.hashes)
        let prioritized = node.updatePriority(FSnapshotUtilities.nodeFrom("p"))
        #expect(FCompoundHash.fromNode(node: prioritized).hashes == computed(prioritized).hashes)
        #expect(FCompoundHash.fromNode(node: prioritized).hashes != first.hashes)
    }
}

// MARK: - The builder before (Sources/FirebaseDatabase/FCompoundHash.swift)

private final class BuilderBefore {
  var splitStrategy: (BuilderBefore) -> Bool
  var currentPaths: [FPath] = []
  var currentHashes: [String] = []

  // NOTE: We use the existence of this to know if we've started building a
  // range (i.e. encountered a leaf node).
  var optHashValueBuilder: String? = nil

  // The current path as a stack. This is used in combination with
  // currentPathDepth to simultaneously store the last leaf node path. The
  // depth is changed when descending and ascending, at the same time the
  // current key is set for the current depth. Because the keys are left
  // unchanged for ascending the path will also contain the path of the last
  // visited leaf node (using lastLeafDepth elements)
  var _currentPath: [String] = []
  var lastLeafDepth: Int
  var currentPathDepth: Int

  var needsComma: Bool

  var currentPath: FPath {
    currentPath(withDepth: currentPathDepth)
  }

  init(splitStrategy: @escaping (BuilderBefore) -> Bool) {
    self.splitStrategy = splitStrategy
    self.lastLeafDepth = -1
    self.currentPathDepth = 0
    self.needsComma = true
  }

  var isBuildingRange: Bool {
      optHashValueBuilder != nil
  }

  /// In UTF-8 bytes, which a native string knows without counting (`count`,
  /// in characters, is linear, and the split strategy asks after every
  /// leaf). Upstream counts UTF-16 units; that only moves where a range ends,
  /// which the client chooses.
  var currentHashLength: Int {
    optHashValueBuilder?.utf8.count ?? 0
  }


  func currentPath(withDepth depth: Int) -> FPath {
    let pieces = _currentPath[0..<depth]
    return FPath(pieces: Array(pieces), andPieceNum: 0)
  }

  func appendKey(_ key: String, toString: inout String) {
    FSnapshotUtilities.appendHashV2Representation(for: key, to: &toString)
  }

  func ensureRange() {
      if !isBuildingRange {
          optHashValueBuilder = "("

          for i in 0..<currentPathDepth {
              let key = _currentPath[i]
              appendKey(key, toString: &optHashValueBuilder!)
              optHashValueBuilder! += ":("
          }
          needsComma = false
      }
  }

  func processLeaf(leafNode: FNode) {
      ensureRange()

      lastLeafDepth = currentPathDepth
      FSnapshotUtilities.appendHashRepresentation(for: leafNode, to: &optHashValueBuilder!, hashVersion: .v2)
      needsComma = true
      if splitStrategy(self) {
          endRange()
      }
  }

    func startChild(key: String) {
        ensureRange()

        if needsComma {
            optHashValueBuilder! += ","
        }
        appendKey(key, toString: &optHashValueBuilder!)
        optHashValueBuilder! += ":("
        if currentPathDepth == _currentPath.count {
            _currentPath.append(key)
        } else {
            _currentPath[currentPathDepth] = key
        }
        currentPathDepth += 1
        needsComma = false
    }

    func endChild() {
        currentPathDepth -= 1
        if isBuildingRange {
            optHashValueBuilder! += ")"
        }
        needsComma = true
    }

    func finishHashing() {
        assert(currentPathDepth == 0,
               "Can't finish hashing in the middle of processing a child")
        if isBuildingRange {
            endRange()
        }

        // Always close with the empty hash for the remaining range to allow simple
        // appending
        currentHashes.append("")
    }

  func endRange() {
      assert(isBuildingRange,
             "Can't end range without starting a range!");
      // Add closing parenthesis for current depth
      for _ in 0 ..< currentPathDepth {
          optHashValueBuilder! += ")"
      }
      optHashValueBuilder! += ")"

      let lastLeafPath = currentPath(withDepth: lastLeafDepth)

      let hash = FStringUtilities.base64EncodedSha1(optHashValueBuilder!)
      currentHashes.append(hash)
      currentPaths.append(lastLeafPath)

      optHashValueBuilder = nil
  }


}

