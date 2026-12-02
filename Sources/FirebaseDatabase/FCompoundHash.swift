/*
 * Copyright 2017 Google
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *      http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

import Foundation
import Synchronization

typealias FCompoundHashSplitStrategy = (FCompoundHashBuilder) -> Bool

public
class FCompoundHashWrapper {
    let wrapped: FCompoundHash
    var posts: [FPath] {
        wrapped.posts
    }
    var hashes: [String] {
        wrapped.hashes
    }

    required init(wrapped: FCompoundHash) {
        self.wrapped = wrapped
    }
    static func fromNode(_ node: FNode) -> FCompoundHashWrapper {
        self.init(wrapped: FCompoundHash.fromNode(node: node))
    }
    static func fromNode(_ node: FNode, splitStrategy: @escaping (FCompoundHashBuilderWrapper) -> Bool) -> FCompoundHashWrapper {
        self.init(wrapped: FCompoundHash.fromNode(node: node, splitStrategy: { sko in splitStrategy(FCompoundHashBuilderWrapper(wrapped: sko))}))
    }

}

class FCompoundHashBuilderWrapper {
    let wrapped: FCompoundHashBuilder
    var currentPath: FPath {
        wrapped.currentPath
    }
    init(wrapped: FCompoundHashBuilder) {
        self.wrapped = wrapped
    }
}

class FCompoundHashBuilder {
  var splitStrategy: FCompoundHashSplitStrategy
  var currentPaths: [FPath] = []
  var currentHashes: [String] = []

  /// The range being built, as the UTF-8 its hash is of: bytes rather than a
  /// `String`, whose appends keep its UTF-8 bookkeeping up to date, which
  /// cost a third of the time.
  var range: [UInt8] = []
  // NOTE: We use this to know if we've started building a range (i.e.
  // encountered a leaf node).
  var isBuildingRange = false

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

  init(splitStrategy: @escaping FCompoundHashSplitStrategy) {
    self.splitStrategy = splitStrategy
    self.lastLeafDepth = -1
    self.currentPathDepth = 0
    self.needsComma = true
  }

  /// In UTF-8 bytes. Upstream counts UTF-16 units; that only moves where a
  /// range ends, which the client chooses.
  var currentHashLength: Int {
    isBuildingRange ? range.count : 0
  }

  /// The key the current path ends with, without making the path.
  var currentKey: String? {
    currentPathDepth > 0 ? _currentPath[currentPathDepth - 1] : nil
  }

  func currentPath(withDepth depth: Int) -> FPath {
    let pieces = _currentPath[0..<depth]
    return FPath(pieces: Array(pieces), andPieceNum: 0)
  }

  func appendKey(_ key: String) {
    FCompoundHash.appendQuoted(key, to: &range)
  }

  func ensureRange() {
      if !isBuildingRange {
          isBuildingRange = true
          range.removeAll(keepingCapacity: true)
          range.append(UInt8(ascii: "("))
          for i in 0..<currentPathDepth {
              appendKey(_currentPath[i])
              range.append(UInt8(ascii: ":"))
              range.append(UInt8(ascii: "("))
          }
          needsComma = false
      }
  }

  func processLeaf(leafNode: FNode) {
      ensureRange()

      lastLeafDepth = currentPathDepth
      FCompoundHash.appendLeaf(leafNode, to: &range)
      needsComma = true
      if splitStrategy(self) {
          endRange()
      }
  }

    func startChild(key: String) {
        ensureRange()

        if needsComma {
            range.append(UInt8(ascii: ","))
        }
        appendKey(key)
        range.append(UInt8(ascii: ":"))
        range.append(UInt8(ascii: "("))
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
            range.append(UInt8(ascii: ")"))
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
          range.append(UInt8(ascii: ")"))
      }
      range.append(UInt8(ascii: ")"))

      let lastLeafPath = currentPath(withDepth: lastLeafDepth)

      let hash = FStringUtilities.sha1(range).base64
      currentHashes.append(hash)
      currentPaths.append(lastLeafPath)

      isBuildingRange = false
  }


}

struct FCompoundHash {
  var posts: [FPath]
  var hashes: [String]

    init(posts: [FPath], hashes: [String]) {
        if posts.count != hashes.count - 1 {
            fatalError("Number of posts need to be n-1 for n hashes in FCompoundHash")
        }
        self.posts = posts
        self.hashes = hashes
    }

    /// The compound hash a listen sends for its cached data. Remembered for
    /// the last few nodes (see `recent`).
    static func fromNode(node: FNode) -> FCompoundHash {
        guard let digest = node.dataHashDigest() else {
            return FCompoundHash.fromNode(node: node,
                                          splitStrategy: FCompoundHash.simpleSizeSplitStrategy(for: node))
        }
        if let hash = recent.withLock({ $0.first { $0.digest == digest }?.hash }) {
            return hash
        }
        let size = estimatedSize(of: node, digest: digest)
        let hash = FCompoundHash.fromNode(node: node, splitStrategy: simpleSizeSplitStrategy(estimatedSize: size))
        remember(digest) { $0.hash = hash }
        return hash
    }

    /// The node's estimated serialized size, which decides whether a listen
    /// sends the compound hash. Remembered for the last few nodes.
    static func estimatedSize(of node: FNode) -> Int {
        guard let digest = node.dataHashDigest() else {
            return FSnapshotUtilities.estimateSerializedNodeSize(node)
        }
        return estimatedSize(of: node, digest: digest)
    }

    private static func estimatedSize(of node: FNode, digest: SHA1Digest) -> Int {
        if let size = recent.withLock({ $0.first { $0.digest == digest }?.estimatedSize }) {
            return size
        }
        let size = FSnapshotUtilities.estimateSerializedNodeSize(node)
        remember(digest) { $0.estimatedSize = size }
        return size
    }

    /// The size estimates and compound hashes of the last few nodes, by their
    /// data hash: a listen sends both hashes of its cached data (the data hash
    /// is cached in the nodes), again for each listen of the same data and for
    /// every listen on a reconnect. Each costs a walk of the whole tree (18 ms
    /// and 3 ms for 10k children).
    private static let recent = Mutex<[Recent]>([])
    private static let recentLimit = 8

    private struct Recent {
        let digest: SHA1Digest
        var estimatedSize: Int?
        var hash: FCompoundHash?
    }

    private static func remember(_ digest: SHA1Digest, _ update: (inout Recent) -> Void) {
        recent.withLock { recent in
            if let index = recent.firstIndex(where: { $0.digest == digest }) {
                update(&recent[index])
            } else {
                var entry = Recent(digest: digest)
                update(&entry)
                recent.append(entry)
                if recent.count > recentLimit {
                    recent.removeFirst()
                }
            }
        }
    }

    static func fromNode(node: FNode,
                  splitStrategy: @escaping FCompoundHashSplitStrategy) -> FCompoundHash {
        if node.isEmpty {
            return FCompoundHash(posts: [], hashes: [""])
        } else {
            let builder = FCompoundHashBuilder(splitStrategy: splitStrategy)
            FCompoundHash.processNode(node, builder: builder)
            builder.finishHashing()
            return FCompoundHash(posts: builder.currentPaths, hashes: builder.currentHashes)
        }
    }

    static func processNode(_ node: FNode, builder: FCompoundHashBuilder) {
        switch node.type {
        case .empty:
            ()
        case .leaf:
            builder.processLeaf(leafNode: node)
        case .children(let children):
            // As enumerateChildrenAndPriority, without a closure per node: a
            // priority goes before the first key that sorts after
            // ".priority".
            let priority = node.getPriority()
            var passedPriorityKey = priority.isEmpty
            for (key, child) in children {
                if !passedPriorityKey && FUtilities.compareKey(key.key, ".priority") == .orderedDescending {
                    passedPriorityKey = true
                    processChild(".priority", priority, builder: builder)
                }
                processChild(key.key, child, builder: builder)
            }
        }
    }

    private static func processChild(_ key: String, _ node: FNode, builder: FCompoundHashBuilder) {
        builder.startChild(key: key)
        processNode(node, builder: builder)
        builder.endChild()
    }

    // MARK: Hash representations

    /// `string` as the v2 hash representation quotes it: in double quotes,
    /// with backslashes and double quotes escaped.
    static func appendQuoted(_ string: String, to output: inout [UInt8]) {
        output.append(UInt8(ascii: "\""))
        var string = string
        string.withUTF8 { utf8 in
            // Most need no escaping: copied whole.
            guard utf8.contains(where: { $0 == UInt8(ascii: "\\") || $0 == UInt8(ascii: "\"") }) else {
                output.append(contentsOf: utf8)
                return
            }
            for byte in utf8 {
                if byte == UInt8(ascii: "\\") || byte == UInt8(ascii: "\"") {
                    output.append(UInt8(ascii: "\\"))
                }
                output.append(byte)
            }
        }
        output.append(UInt8(ascii: "\""))
    }

    /// A leaf's v2 hash representation, as
    /// `FSnapshotUtilities.appendHashRepresentation` writes it.
    static func appendLeaf(_ leafNode: FNode, to output: inout [UInt8]) {
        guard case let .leaf(leafValue) = leafNode.type else {
            return
        }
        let priority = leafNode.getPriority()
        if !priority.isEmpty {
            output.append(contentsOf: "priority:".utf8)
            appendLeaf(priority, to: &output)
            output.append(UInt8(ascii: ":"))
        }
        switch leafValue {
        case .bool(let value):
            output.append(contentsOf: value ? "boolean:true".utf8 : "boolean:false".utf8)
        case .int64, .double:
            // As doubles, as the server (and upstream, and Android) hash numbers:
            // the bits in 16 lowercase hex digits.
            output.append(contentsOf: "number:".utf8)
            let bits = leafValue.doubleValue!.bitPattern
            for shift in stride(from: 60, through: 0, by: -4) {
                output.append(hexDigits[Int((bits >> UInt64(shift)) & 0xf)])
            }
        case .string(let value):
            output.append(contentsOf: "string:".utf8)
            appendQuoted(value, to: &output)
        case .deferredValue:
            fatalError("Deferred values should be resolved before hashing")
        }
    }

    private static let hexDigits = Array("0123456789abcdef".utf8)

    static func simpleSizeSplitStrategy(for node: FNode) -> FCompoundHashSplitStrategy {
        simpleSizeSplitStrategy(estimatedSize: FSnapshotUtilities.estimateSerializedNodeSize(node))
    }

    static func simpleSizeSplitStrategy(estimatedSize: Int) -> FCompoundHashSplitStrategy {

        // Splits for
        // 1k -> 512 (2 parts)
        // 5k -> 715 (7 parts)
        // 100k -> 3.2k (32 parts)
        // 500k -> 7k (71 parts)
        // 5M -> 23k (228 parts)
        let splitThreshold = max(512, Int(sqrt(Double(estimatedSize * 100))))

        return { builder in
          // Never split on priorities
            return builder.currentHashLength > splitThreshold &&
            builder.currentKey != ".priority"
        }
    }
}
