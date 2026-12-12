// Copyright 2023 Google LLC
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

/** @var kVerifyAssertionEndpoint
    @brief The "verifyAssertion" endpoint.
 */
private let kVerifyAssertionEndpoint = "verifyAssertion"

/** @var kProviderIDKey
    @brief The key for the "providerId" value in the request.
 */
private let kProviderIDKey = "providerId"

/** @var kProviderIDTokenKey
    @brief The key for the "id_token" value in the request.
 */
private let kProviderIDTokenKey = "id_token"

/** @var kProviderNonceKey
    @brief The key for the "nonce" value in the request.
 */
private let kProviderNonceKey = "nonce"

/** @var kProviderAccessTokenKey
    @brief The key for the "access_token" value in the request.
 */
private let kProviderAccessTokenKey = "access_token"

/** @var kProviderOAuthTokenSecretKey
    @brief The key for the "oauth_token_secret" value in the request.
 */
private let kProviderOAuthTokenSecretKey = "oauth_token_secret"

/** @var kIdentifierKey
    @brief The key for the "identifier" value in the request.
 */
private let kIdentifierKey = "identifier"

/** @var kRequestURIKey
    @brief The key for the "requestUri" value in the request.
 */
private let kRequestURIKey = "requestUri"

/** @var kPostBodyKey
    @brief The key for the "postBody" value in the request.
 */
private let kPostBodyKey = "postBody"

/** @var kPendingTokenKey
    @brief The key for the "pendingToken" value in the request.
 */
private let kPendingTokenKey = "pendingToken"

/** @var kAutoCreateKey
    @brief The key for the "autoCreate" value in the request.
 */
private let kAutoCreateKey = "autoCreate"

/** @var kIDTokenKey
    @brief The key for the "idToken" value in the request. This is actually the STS Access Token,
        despite it's confusing (backwards compatiable) parameter name.
 */
private let kIDTokenKey = "idToken"

/** @var kReturnSecureTokenKey
    @brief The key for the "returnSecureToken" value in the request.
 */
private let kReturnSecureTokenKey = "returnSecureToken"

/** @var kReturnIDPCredentialKey
    @brief The key for the "returnIdpCredential" value in the request.
 */
private let kReturnIDPCredentialKey = "returnIdpCredential"

/** @var kSessionIDKey
    @brief The key for the "sessionID" value in the request.
 */
private let kSessionIDKey = "sessionId"

/** @var kTenantIDKey
    @brief The key for the tenant id value in the request.
 */
private let kTenantIDKey = "tenantId"

/** @var kUserKey
    @brief The key for the "user" value in the request. The value is a JSON object that contains the
   name of the user.
 */
private let kUserKey = "user"

/** @var kNameKey
    @brief The key for the "name" value in the request. The value is a JSON object that contains the
   first and/or last name of the user.
 */
private let kNameKey = "name"

/** @var kFirstNameKey
    @brief The key for the "firstName" value in the request.
 */
private let kFirstNameKey = "firstName"

/** @var kLastNameKey
    @brief The key for the "lastName" value in the request.
 */
private let kLastNameKey = "lastName"

/** @class FIRVerifyAssertionRequest
    @brief Represents the parameters for the verifyAssertion endpoint.
    @see https://developers.google.com/identity/toolkit/web/reference/relyingparty/verifyAssertion
 */
@available(iOS 13, tvOS 13, macOS 15.0, macCatalyst 13, watchOS 7, *)
 struct VerifyAssertionRequest: IdentityToolkitRequest,
  AuthRPCRequest {
     typealias Response = VerifyAssertionResponse
  /** @property requestURI
      @brief The URI to which the IDP redirects the user back. It may contain federated login result
          params added by the IDP.
   */
  var requestURI: String?

  /** @property pendingToken
      @brief The Firebase ID Token for the IDP pending to be confirmed by the user.
   */
  var pendingToken: String?

  /** @property accessToken
      @brief The STS Access Token for the authenticated user, only needed for linking the user.
   */
  public var accessToken: String?

  /** @property returnSecureToken
      @brief Whether the response should return access token and refresh token directly.
      @remarks The default value is @c YES .
   */
  var returnSecureToken: Bool = false

  // MARK: - Components of "postBody"

  /** @property providerID
      @brief The ID of the IDP whose credentials are being presented to the endpoint.
   */
  public let providerID: String

  /** @property providerAccessToken
      @brief An access token from the IDP.
   */
  var providerAccessToken: String?

  /** @property providerIDToken
      @brief An ID Token from the IDP.
   */
  var providerIDToken: String?

  /** @property providerRawNonce
      @brief An raw nonce from the IDP.
   */
  var providerRawNonce: String?

  /** @property returnIDPCredential
      @brief Whether the response should return the IDP credential directly.
   */
  var returnIDPCredential: Bool = false

  /** @property providerOAuthTokenSecret
      @brief A session ID used to map this request to a headful-lite flow.
   */
  var sessionID: String?

  /** @property providerOAuthTokenSecret
      @brief An OAuth client secret from the IDP.
   */
  var providerOAuthTokenSecret: String?

  /** @property inputEmail
      @brief The originally entered email in the UI.
   */
  var inputEmail: String?

  /** @property autoCreate
      @brief A flag that indicates whether or not the user should be automatically created.
   */
  var autoCreate: Bool = false

  /** @property fullName
      @brief A full name from the IdP.
   */
  var fullName: PersonNameComponents?

  /** @var response
      @brief The corresponding response for this request
   */

     var useStaging: Bool { false }
     var useIdentityPlatform: Bool { false }
     var endpoint: String { kVerifyAssertionEndpoint }
     var requestConfiguration: AuthRequestConfiguration

  public init(providerID: String, requestConfiguration: AuthRequestConfiguration) {
    self.providerID = providerID
    returnSecureToken = true
    autoCreate = true
    returnIDPCredential = true
      self.requestConfiguration = requestConfiguration
  }

}

extension VerifyAssertionRequest {
  /// The parameters sent in the `postBody` value, in order.
  private var postBodyQueryItems: [URLQueryItem] {
    var queryItems = [URLQueryItem(name: kProviderIDKey, value: providerID)]
    if let providerIDToken {
      queryItems.append(URLQueryItem(name: kProviderIDTokenKey, value: providerIDToken))
    }
    if let providerRawNonce {
      queryItems.append(URLQueryItem(name: kProviderNonceKey, value: providerRawNonce))
    }
    if let providerAccessToken {
      queryItems.append(URLQueryItem(name: kProviderAccessTokenKey, value: providerAccessToken))
    }
    if let providerOAuthTokenSecret {
      queryItems.append(URLQueryItem(name: kProviderOAuthTokenSecretKey,
                                     value: providerOAuthTokenSecret))
    }
    if let inputEmail {
      queryItems.append(URLQueryItem(name: kIdentifierKey, value: inputEmail))
    }
    if fullName?.givenName != nil || fullName?.familyName != nil {
      var nameDict = [String: String]()
      if let given = fullName?.givenName {
        nameDict[kFirstNameKey] = given
      }
      if let lastName = fullName?.familyName {
        nameDict[kLastNameKey] = lastName
      }
      let jsonEncoder = JSONEncoder()
      jsonEncoder.outputFormatting = .sortedKeys
      // Encoding a dictionary of strings can't fail.
      if let userJSON = try? jsonEncoder.encode([kNameKey: nameDict]) {
        queryItems.append(URLQueryItem(name: kUserKey,
                                       value: String(decoding: userJSON, as: UTF8.self)))
      }
    }
    return queryItems
  }

  // MARK: - Diagnostics (upstream 13.3.0, #17103)

  // These messages name the `postBody` parameters but never include their values, which can be
  // tokens or other credentials.

  /// The names of the `postBody` parameters whose value is an empty string.
  var emptyPostBodyParameterNames: [String] {
    postBodyQueryItems.filter { $0.value?.isEmpty == true }.map(\.name)
  }

  /// A warning to log before sending the request, or `nil` if no `postBody` parameter is empty.
  var emptyPostBodyParametersWarning: String? {
    let names = emptyPostBodyParameterNames
    guard let lastName = names.last else {
      return nil
    }
    let emptyDescription: String
    switch names.count {
    case 1:
      emptyDescription = "an empty \(lastName)"
    case 2:
      emptyDescription = "empty values for \(names[0]) and \(lastName)"
    default:
      emptyDescription =
        "empty values for \(names.dropLast().joined(separator: ", ")), and \(lastName)"
    }
    return "\(requestDescription) has \(emptyDescription). If you don't have a value, omit " +
      "the parameter or pass nil instead of an empty string. The server can reject empty " +
      "values, for example with INVALID_IDP_RESPONSE."
  }

  /// A summary of a failed request to log at debug level.
  func failureSummary(for error: Error) -> String {
    let nsError = error as NSError
    let errorName = nsError.userInfo[AuthErrors.userInfoNameKey] as? String ?? nsError.domain
    let parameters = postBodyQueryItems.map { item in
      item.value?.isEmpty == true ? "\(item.name) (empty)" : item.name
    }
    return "\(requestDescription) failed with \(errorName) (\(nsError.code)). " +
      "postBody parameters sent: \(parameters.joined(separator: ", "))."
  }

  /// How the messages refer to the request. The provider ID can be empty, because the public
  /// credential APIs accept any string.
  private var requestDescription: String {
    providerID.isEmpty ? "The verifyAssertion request" :
      "The verifyAssertion request for \(providerID)"
  }

  public func encode(to encoder: any Encoder) throws {
    guard providerIDToken != nil || providerAccessToken != nil || pendingToken != nil ||
      requestURI != nil else {
      fatalError("One of IDToken, accessToken, pendingToken, or requestURI must be supplied.")
    }
    let queryItems = postBodyQueryItems
    var components = URLComponents()
    components.queryItems = queryItems

    var c = encoder.container(keyedBy: AuthRPCCodingKey.self)
    // Unused by the server, but required.
    try c.encode(requestURI ?? "http://localhost", forKey: .init(kRequestURIKey))
    try c.encodeIfPresent(components.query, forKey: .init(kPostBodyKey))
    try c.encodeIfPresent(pendingToken, forKey: .init(kPendingTokenKey))
    try c.encodeIfPresent(accessToken, forKey: .init(kIDTokenKey))
    if returnSecureToken {
      try c.encode(true, forKey: .init(kReturnSecureTokenKey))
    }
    if returnIDPCredential {
      try c.encode(true, forKey: .init(kReturnIDPCredentialKey))
    }
    try c.encodeIfPresent(sessionID, forKey: .init(kSessionIDKey))
    try c.encodeIfPresent(tenantID, forKey: .init(kTenantIDKey))
    try c.encode(autoCreate, forKey: .init(kAutoCreateKey))
  }
}
