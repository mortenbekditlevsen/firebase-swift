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

/// Upstream 13.3.0 (#17103): a sign-in with an identity provider's credential warns about empty
/// values, and a failed one logs which parameters it sent, never their values.
struct VerifyAssertionDiagnosticsTests {
  private let configuration = AuthRequestConfiguration(apiKey: "key", appID: "app")

  private func request(providerID: String = "apple.com", idToken: String? = nil,
                       nonce: String? = nil, accessToken: String? = nil) -> VerifyAssertionRequest {
    var request = VerifyAssertionRequest(providerID: providerID,
                                         requestConfiguration: configuration)
    request.providerIDToken = idToken
    request.providerRawNonce = nonce
    request.providerAccessToken = accessToken
    return request
  }

  @Test func warnsAboutOneEmptyValue() {
    let request = request(idToken: "secretIDToken", nonce: "secretNonce", accessToken: "")
    #expect(request.emptyPostBodyParameterNames == ["access_token"])
    #expect(request.emptyPostBodyParametersWarning ==
      "The verifyAssertion request for apple.com has an empty access_token. If you don't " +
      "have a value, omit the parameter or pass nil instead of an empty string. The server " +
      "can reject empty values, for example with INVALID_IDP_RESPONSE.")
  }

  @Test func warnsAboutTwoEmptyValues() {
    let request = request(idToken: "secretIDToken", nonce: "", accessToken: "")
    #expect(request.emptyPostBodyParameterNames == ["nonce", "access_token"])
    #expect(request.emptyPostBodyParametersWarning?
      .hasPrefix("The verifyAssertion request for apple.com has empty values for nonce and " +
        "access_token.") == true)
  }

  @Test func warnsAboutThreeEmptyValues() {
    let request = request(idToken: "", nonce: "", accessToken: "")
    #expect(request.emptyPostBodyParametersWarning?
      .hasPrefix("The verifyAssertion request for apple.com has empty values for id_token, " +
        "nonce, and access_token.") == true)
  }

  @Test func nilValuesAreNotEmpty() {
    let request = request(idToken: "secretIDToken", nonce: "secretNonce")
    #expect(request.emptyPostBodyParameterNames.isEmpty)
    #expect(request.emptyPostBodyParametersWarning == nil)
  }

  @Test func theFailureSummaryNamesParametersWithoutValues() {
    let request = request(idToken: "secretIDToken", nonce: "secretNonce", accessToken: "")
    let summary = request.failureSummary(
      for: AuthErrorUtils.invalidCredentialError(message: "Invalid OAuth response from apple.com")
    )
    #expect(summary ==
      "The verifyAssertion request for apple.com failed with ERROR_INVALID_CREDENTIAL " +
      "(17004). postBody parameters sent: providerId, id_token, nonce, access_token (empty).")
    #expect(!summary.contains("secret"))
  }

  @Test func anEmptyProviderID() {
    let request = request(providerID: "", idToken: "secretIDToken")
    #expect(request.emptyPostBodyParametersWarning ==
      "The verifyAssertion request has an empty providerId. If you don't have a value, omit " +
      "the parameter or pass nil instead of an empty string. The server can reject empty " +
      "values, for example with INVALID_IDP_RESPONSE.")
  }

  /// The warning doesn't change the request: the empty value is still sent.
  @Test func anEmptyValueIsStillSent() throws {
    let request = request(idToken: "secretIDToken", accessToken: "")
    let body = try #require(
      try JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any]
    )
    #expect(body["postBody"] as? String ==
      "providerId=apple.com&id_token=secretIDToken&access_token=")
  }
}
