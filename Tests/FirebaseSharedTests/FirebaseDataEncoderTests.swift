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

import FirebaseShared
import Foundation
import Testing

@Suite struct FirebaseDataEncoderTests {
  /// Asks for the nested containers at each key twice, writing once into each.
  private struct NestedTwice: Encodable {
    enum CodingKeys: String, CodingKey { case map, list, inner, a, b }

    func encode(to encoder: any Encoder) throws {
      var container = encoder.container(keyedBy: CodingKeys.self)
      var first = container.nestedContainer(keyedBy: CodingKeys.self, forKey: .map)
      try first.encode(1, forKey: .a)
      var second = container.nestedContainer(keyedBy: CodingKeys.self, forKey: .map)
      try second.encode(2, forKey: .b)
      // A level down, too.
      var inner = second.nestedContainer(keyedBy: CodingKeys.self, forKey: .inner)
      try inner.encode(3, forKey: .a)
      var innerAgain = second.nestedContainer(keyedBy: CodingKeys.self, forKey: .inner)
      try innerAgain.encode(4, forKey: .b)

      var list = container.nestedUnkeyedContainer(forKey: .list)
      try list.encode("x")
      var listAgain = container.nestedUnkeyedContainer(forKey: .list)
      try listAgain.encode("y")
    }
  }

  /// The same container both times, on every platform (swift-corelibs-foundation
  /// hands nested Foundation containers back as Swift copies).
  @Test func nestedContainersAskedForAgainAreTheSame() throws {
    let encoded = try #require(FirebaseDataEncoder().encode(NestedTwice()) as? [String: Any])
    let map = try #require(encoded["map"] as? [String: Any])
    #expect(map["a"] as? Int == 1)
    #expect(map["b"] as? Int == 2)
    let inner = try #require(map["inner"] as? [String: Any])
    #expect(inner["a"] as? Int == 3)
    #expect(inner["b"] as? Int == 4)
    #expect(encoded["list"] as? [String] == ["x", "y"])
  }
}
