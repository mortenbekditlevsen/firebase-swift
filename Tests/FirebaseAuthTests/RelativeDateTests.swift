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

@testable import FirebaseAuth
import Foundation
import Testing

/// The backend sends `expiresIn` as a string, and production sends `oauthExpireIn` (in
/// verifyAssertion's response, after signing in with a provider such as Microsoft) as a number.
struct RelativeDateTests {
  private struct Lifetimes: Decodable {
    let expiresIn: RelativeDate
    let oauthExpireIn: RelativeDate
  }

  @Test func acceptsAStringOrANumber() throws {
    let json = #"{"expiresIn": "3600", "oauthExpireIn": 5183999}"#
    let lifetimes = try JSONDecoder().decode(Lifetimes.self, from: Data(json.utf8))
    #expect(abs(lifetimes.expiresIn.date.timeIntervalSinceNow - 3600) < 60)
    // A provider's token can live for longer than Firebase's cap of a day.
    let oauthExpirationDate = try #require(lifetimes.oauthExpireIn.uncappedDate)
    #expect(abs(oauthExpirationDate.timeIntervalSinceNow - 5_183_999) < 60)
  }

  @Test func rejectsOtherTypes() {
    #expect(throws: DecodingError.self) {
      try JSONDecoder().decode([RelativeDate].self, from: Data(#"[true]"#.utf8))
    }
  }
}
