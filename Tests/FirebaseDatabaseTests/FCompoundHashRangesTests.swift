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

/// Compound hashes whose ranges end between the children (`byChildren`):
/// each range as the builder hashes it when ended there, and a change only
/// touching its own range.
///
/// Serialized, and yielding between trees: in parallel, the tests held the
/// concurrency pool's threads for seconds, so other suites' timing checks
/// failed (on CI's Linux runners).
@Suite(.serialized)
struct FCompoundHashRangesTests {
    /// A node with many children, random below them, sometimes with a
    /// priority and numeric keys.
    private func manyChildren(using random: inout SeededRandom) -> FNode {
        var value: [String: Any] = [:]
        for index in 0 ..< Int.random(in: 20 ..< 400, using: &random) {
            let key = Bool.random(using: &random) ? "\(index)" : "-K\(index)x"
            value[key] = randomJSON(depth: 2, using: &random)
        }
        if Bool.random(using: &random) {
            value[".priority"] = Bool.random(using: &random) ? "p" : 3
        }
        return FSnapshotUtilities.nodeFrom(value)
    }

    private func byChildren(_ node: FNode, remembering: Bool = false) -> FCompoundHash? {
        FCompoundHash.byChildren(node, estimatedSize: FSnapshotUtilities.estimateSerializedNodeSize(node),
                                 remembering: remembering)
    }

    @Test func theRangesAreTheBuildersEndedBetweenChildren() async throws {
        var random = SeededRandom(seed: 0x4A4E_6E5)
        var tested = 0
        for _ in 0 ..< 200 {
            await Task.yield()
            let node = manyChildren(using: &random)
            guard let hash = byChildren(node) else { continue }
            tested += 1
            let posts = Set(hash.posts.map(\.description))
            let built = FCompoundHash.fromNode(node: node) { posts.contains($0.currentPath.description) }
            #expect(hash.hashes == built.hashes, "\(node.val())")
            #expect(hash.posts.map(\.description) == built.posts.map(\.description), "\(node.val())")
            #expect(hash.hashes.count >= 3)
        }
        #expect(tested > 150)
    }

    @Test func aChangeOnlyTouchesItsRange() async throws {
        var random = SeededRandom(seed: 0xC4A9_6E)
        var tested = 0
        for _ in 0 ..< 100 {
            await Task.yield()
            let node = manyChildren(using: &random)
            guard let before = byChildren(node), case .children(let children) = node.type else { continue }
            // A number for another: the same size, so the same ranges.
            let numbers = children.filter { if case .leaf(.int64) = $0.value.type { true } else { false } }
            guard let key = numbers.randomElement(using: &random)?.key.key else { continue }
            let changed = node.updateImmediateChild(key, withNewChild: .leaf(.int64(2_000_000)))
            let after = try #require(byChildren(changed))
            #expect(after.posts.map(\.description) == before.posts.map(\.description))
            #expect(zip(after.hashes, before.hashes).filter { $0 != $1 }.count == 1)
            tested += 1
        }
        #expect(tested > 50)
    }

    @Test func rememberedRangesAreTheComputedOnes() async throws {
        var random = SeededRandom(seed: 0x4E3E)
        for _ in 0 ..< 50 {
            await Task.yield()
            var node = manyChildren(using: &random)
            guard case .children(let children) = node.type else { continue }
            for step in 0 ..< 5 {
                let key = children[Int.random(in: 0 ..< children.count, using: &random)].key.key
                node = node.updateChild(FPath(with: "\(key)/step"), withNewChild: .leaf(.int64(Int64(step))))
                let remembered = byChildren(node, remembering: true)
                #expect(remembered?.hashes == byChildren(node)?.hashes)
                #expect(remembered?.posts.map(\.description) == byChildren(node)?.posts.map(\.description))
            }
        }
    }

    @Test func listensUseThemForManyChildren() {
        var value: [String: Any] = [:]
        for index in 0 ..< 2000 {
            value["item\(index)"] = ["name": "item \(index)", "count": index]
        }
        let node = FSnapshotUtilities.nodeFrom(value)
        #expect(FCompoundHash.fromNode(node: node).hashes == byChildren(node)?.hashes)
        // A few big children get upstream's ranges.
        let big = FSnapshotUtilities.nodeFrom(["a": value, "b": value])
        #expect(byChildren(big) == nil)
    }
}
