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

/// Keys and paths are checked by their UTF-8 now; the same as by the
/// `CharacterSet`s before, for strings with every character that matters.
struct FValidationKeyTests {
    private static let pieces = ["a", "Z", "0", " ", ".", "#", "$", "[", "]", "/", "\\", "æ", "😀",
                                 "\u{E000}", "\u{0}", "\u{2E}\u{301}", "．", "＃", "-", "_"]

    @Test func keysAndPathsAsWithCharacterSets() {
        let invalidKey = CharacterSet(charactersIn: "[].#$/")
        let invalidPath = CharacterSet(charactersIn: "[].#$")
        var random = SeededRandom(seed: 0x6B65_7973)
        for _ in 0 ..< 5000 {
            let string = (0 ..< Int.random(in: 0 ... 6, using: &random))
                .map { _ in Self.pieces.randomElement(using: &random)! }.joined()
            #expect(FValidation.isValidKey(string)
                == (!string.isEmpty && string.rangeOfCharacter(from: invalidKey) == nil), "\(string)")
            #expect(FValidation.isValidPathString(string)
                == (!string.isEmpty && string.rangeOfCharacter(from: invalidPath) == nil), "\(string)")
        }
    }

    /// Null and collections are told apart without casting a collection to a
    /// Foundation class.
    @Test func nullsAndCollections() {
        #expect(isNull(NSNull()))
        #expect(!isNull(["a": 1] as [String: Any]))
        #expect(!isNull([1, 2]))
        #expect(!isNull(NSDictionary(dictionary: ["a": 1])))
        #expect(!isNull(0))
        #expect(isSwiftCollection(["a": 1] as [String: Any]))
        #expect(isSwiftCollection([Int]()))
        #expect(!isSwiftCollection("a"))
        #expect(!isSwiftCollection(NSNull()))
        #expect(!isSwiftCollection(NSNumber(value: 1)))
    }

    /// Writes of every kind of value make the nodes they made before.
    @Test func nodesFromValues() {
        let value: [String: Any] = [
            "string": "s", "int": 1, "double": 2.5, "bool": true, "null": NSNull(),
            "array": [1, "two", NSNull(), ["three": 3]] as [Any],
            "foundation": NSDictionary(dictionary: ["n": NSNumber(value: 4), "b": NSNumber(value: false)]),
            "foundationArray": NSArray(array: [NSNumber(value: 5)]),
            "timestamp": [".sv": "timestamp"], "increment": [".sv": ["increment": 1]],
            "prioritized": [".value": "v", ".priority": 1],
        ]
        let node = FSnapshotUtilities.nodeFrom(value)
        #expect(node.getImmediateChild("string").val() as? String == "s")
        #expect((node.getImmediateChild("int").val() as? NSNumber)?.intValue == 1)
        #expect((node.getImmediateChild("double").val() as? NSNumber)?.doubleValue == 2.5)
        #expect(node.getImmediateChild("bool").val() as? Bool == true)
        #expect(node.getImmediateChild("null").isEmpty)
        #expect(node.getImmediateChild("array").numChildren() == 3)
        #expect((node.getChild(FPath(with: "foundation/n")).val() as? NSNumber)?.intValue == 4)
        #expect(node.getChild(FPath(with: "foundation/b")).val() as? Bool == false)
        #expect(node.getChild(FPath(with: "foundationArray/0")).val() as? NSNumber == 5)
        guard case .leaf(.deferredValue(.timestamp)) = node.getImmediateChild("timestamp").type else {
            Issue.record("timestamp: \(node.getImmediateChild("timestamp"))")
            return
        }
        guard case .leaf(.deferredValue(.increment)) = node.getImmediateChild("increment").type else {
            Issue.record("increment: \(node.getImmediateChild("increment"))")
            return
        }
        #expect(node.getImmediateChild("prioritized").val() as? String == "v")
        #expect((node.getImmediateChild("prioritized").getPriority().val() as? NSNumber)?.intValue == 1)
    }
}
