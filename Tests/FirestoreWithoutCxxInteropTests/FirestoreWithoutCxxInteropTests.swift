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

import FirebaseFirestore
import Foundation
import Testing

/// FirebaseFirestore imported without Swift's C++ interoperability, as the
/// README promises: the module hides its C++ wrapper (an internal import, and
/// library evolution, so importers don't need it for type layouts). This
/// target fails to build if the wrapper leaks into the public interface.
struct FirestoreWithoutCxxInteropTests {
    struct City: Codable, Equatable {
        var name: String
        var founded: Timestamp
        var location: GeoPoint
    }

    @Test func codableValuesRoundTrip() throws {
        let city = City(name: "Copenhagen", founded: Timestamp(seconds: -25_000_000_000, nanoseconds: 0),
                        location: GeoPoint(latitude: 55.68, longitude: 12.57))
        let encoded = try Firestore.Encoder().encode(city)
        #expect(encoded["name"] as? String == "Copenhagen")
        #expect(try Firestore.Decoder().decode(City.self, from: encoded) == city)
    }

    @Test func fieldPathsAndValues() {
        #expect(FieldPath(["a", "b"]) == FieldPath(["a", "b"]))
        #expect(FieldPath.documentID() != FieldPath(["a"]))
        _ = FieldValue.serverTimestamp()
    }
}
