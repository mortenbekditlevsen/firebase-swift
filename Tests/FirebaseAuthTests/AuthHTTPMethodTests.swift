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

import Foundation
import XCTest

@testable import FirebaseAuth

/// The HTTP method each request is sent with. Production answers a POST to getProjectConfig,
/// which has no body, with an HTML 404, while the emulator accepts it.
@available(iOS 13, tvOS 13, macOS 15.0, macCatalyst 13, watchOS 7, *)
final class AuthHTTPMethodTests: XCTestCase {
  private let configuration = AuthRequestConfiguration(apiKey: "APIKey", appID: "appID")

  func testRequestWithoutBodyIsGET() async throws {
    let request = GetProjectConfigRequest(requestConfiguration: configuration)
    XCTAssertFalse(request.containsPostBody())
    let urlRequest = try await AuthBackendRPCIssuerImplementation.urlRequest(
      for: request, body: nil, contentType: "application/json"
    )
    XCTAssertEqual(urlRequest.httpMethod, "GET")
    XCTAssertNil(urlRequest.httpBody)
    XCTAssertEqual(
      urlRequest.url?.absoluteString,
      "https://www.googleapis.com/identitytoolkit/v3/relyingparty/getProjectConfig?key=APIKey"
    )
  }

  func testRequestWithBodyIsPOST() async throws {
    let request = GetProjectConfigRequest(requestConfiguration: configuration)
    let body = Data("{}".utf8)
    let urlRequest = try await AuthBackendRPCIssuerImplementation.urlRequest(
      for: request, body: body, contentType: "application/json"
    )
    XCTAssertEqual(urlRequest.httpMethod, "POST")
    XCTAssertEqual(urlRequest.httpBody, body)
  }
}
