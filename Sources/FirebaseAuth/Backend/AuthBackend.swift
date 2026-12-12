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
import Synchronization

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

//import FirebaseCore
//import FirebaseCoreExtension
//import FirebaseCoreInternal
//#if COCOAPODS
//  import GTMSessionFetcher
//#else
//  import GTMSessionFetcherCore
//#endif


@available(iOS 13, tvOS 13, macOS 15.0, macCatalyst 13, watchOS 7, *)
protocol AuthBackendRPCIssuer: Sendable {
  /** @fn
      @brief Asynchronously sends a POST request.
      @param requestConfiguration The request to be made.
      @param URL The request URL.
      @param body Request body.
      @param contentType Content type of the body.
      @param handler provided that handles POST response. Invoked asynchronously on the auth global
          work queue in the future.
   */
    func asyncPostToURL<T: AuthRPCRequest>(withRequest request: T,
                      body: Data?,
                      contentType: String) async throws -> Data
}

@available(iOS 13, tvOS 13, macOS 15.0, macCatalyst 13, watchOS 7, *)
struct AuthBackendRPCIssuerImplementation: AuthBackendRPCIssuer {
  let fetcherService: URLSession

    init() {
        let configuration = URLSessionConfiguration.default
        configuration.httpAdditionalHeaders = ["User-Agent": AuthBackend.authUserAgent()]

        let queue = OperationQueue()
        queue.underlyingQueue = kAuthGlobalWorkQueue

        fetcherService = URLSession(configuration: configuration, delegate: nil, delegateQueue: queue)

    // Avoid reusing the session to prevent
    // https://github.com/firebase/firebase-ios-sdk/issues/1261
//    fetcherService.reuseSession = false
        // XXX TODO: LOOK AT REUSE ISSUE
  }

    func asyncPostToURL<T: AuthRPCRequest>(withRequest request: T,
                             body: Data?,
                             contentType: String) async throws -> Data {
      let request = try await Self.urlRequest(for: request, body: body, contentType: contentType)
      let (data, _) = try await self.fetcherService.data(for: request)
      return data
    }

    /// The HTTP request for `request`: a POST with `body`, or a GET without one, as upstream's
    /// fetcher sends it. A request without a body, such as getProjectConfig, must be a GET:
    /// production answers a POST to it with an HTML 404 (the emulator accepts either).
    static func urlRequest<T: AuthRPCRequest>(for request: T,
                                              body: Data?,
                                              contentType: String) async throws -> URLRequest {
      var urlRequest = try await AuthBackend.request(withURL: request.requestURL(),
                                                     contentType: contentType,
                                                     requestConfiguration: request.requestConfiguration)
      if let body {
        urlRequest.httpBody = body
        urlRequest.httpMethod = "POST"
      } else {
        urlRequest.httpMethod = "GET"
      }
      return urlRequest
    }
}

@available(iOS 13, tvOS 13, macOS 15.0, macCatalyst 13, watchOS 7, *)
 final class AuthBackend: Sendable {
  static func authUserAgent() -> String {
      // XXX TODO:
      // GTMUseragent is bundle id followed by a space and
      // then the os version. Fake for now
      let gtmUserAgent = "1.2.3 16.5"
      return "FirebaseAuth.iOS/\(FirebaseVersion()) \(gtmUserAgent)"
  }

  private static let gBackendImplementation: Mutex<AuthBackendImplementation?> = .init(nil)

  class func setDefaultBackendImplementationWithRPCIssuer(issuer: AuthBackendRPCIssuer?) {
    let defaultImplementation = AuthBackendRPCImplementation(rpcIssuer: issuer)
    gBackendImplementation.withLock { $0 = defaultImplementation }
  }

  class func implementation() -> AuthBackendImplementation {
    gBackendImplementation.withLock { current in
      if let current { return current }
      let new = AuthBackendRPCImplementation(rpcIssuer: nil)
      current = new
      return new
    }
  }

  /** @fn postWithRequest:response:callback:
      @brief Calls the RPC using HTTP POST.
      @remarks Possible error responses:
          @see FIRAuthInternalErrorCodeRPCRequestEncodingError
          @see FIRAuthInternalErrorCodeJSONSerializationError
          @see FIRAuthInternalErrorCodeNetworkError
          @see FIRAuthInternalErrorCodeUnexpectedErrorResponse
          @see FIRAuthInternalErrorCodeUnexpectedResponse
          @see FIRAuthInternalErrorCodeRPCResponseDecodingError
      @param request The request.
      @param callback The callback for both success and failure.
   */
     class func post<T: AuthRPCRequest>(withRequest request: T) async throws -> T.Response {
    try await implementation().post(withRequest: request)
  }

  // TODO: Why does this need to be public to be visible by unit tests?
  class func request(withURL url: URL,
                            contentType: String,
                            requestConfiguration: AuthRequestConfiguration) async throws -> URLRequest
     {
    var request = URLRequest(url: url)
    request.setValue(contentType, forHTTPHeaderField: "Content-Type")
    let additionalFrameworkMarker = requestConfiguration
      .additionalFrameworkMarker ?? "FirebaseCore-iOS"
      let clientVersion = "iOS/FirebaseSDK/\(FirebaseVersion())/\(additionalFrameworkMarker)"
    request.setValue(clientVersion, forHTTPHeaderField: "X-Client-Version")
    request.setValue(Bundle.main.bundleIdentifier, forHTTPHeaderField: "X-Ios-Bundle-Identifier")
    request.setValue(requestConfiguration.appID, forHTTPHeaderField: "X-Firebase-GMPID")
    // TODO: Enable for SPM. Can we directly call the Swift library?
    #if COCOAPODS
      if let heartbeatLogger = requestConfiguration.heartbeatLogger {
        request.setValue(
          FIRHeaderValueFromHeartbeatsPayload(heartbeatLogger.flushHeartbeatsIntoPayload()),
          forHTTPHeaderField: "X-Firebase-Client"
        )
      }
    #endif
    let preferredLocalizations = Bundle.main.preferredLocalizations
    if preferredLocalizations.count > 0 {
      request.setValue(preferredLocalizations.first, forHTTPHeaderField: "Accept-Language")
    }
    if let languageCode = requestConfiguration.languageCode,
       languageCode.count > 0 {
      request.setValue(languageCode, forHTTPHeaderField: "X-Firebase-Locale")
    }
    if let appCheck = requestConfiguration.appCheck {
      let tokenResult = await appCheck.getToken(forcingRefresh: false)
      if let error = tokenResult.error {
        AuthLog.logWarning(code: "I-AUT000018",
                           message: "Error getting App Check token; using placeholder " +
                             "token instead. Error: \(error)")
      }
      request.setValue(tokenResult.token, forHTTPHeaderField: "X-Firebase-AppCheck")
    }
    return request
  }
}

struct ErrorMessageResponse: Decodable {
    let errorMessage: String
}

/// The server error envelope used by Identity Toolkit endpoints. Both the
/// `respond(serverErrorMessage:)` test helper and the real server emit this
/// shape: `{"error": {"message": "...", "errors": [{"reason": "..."}]}}`.
struct ServerErrorEnvelope: Decodable {
    struct Body: Decodable {
        let message: String
        let errors: [UnderlyingError]?
    }
    struct UnderlyingError: Decodable {
        let reason: String
    }
    let error: Body
}

@available(iOS 13, tvOS 13, macOS 15.0, macCatalyst 13, watchOS 7, *)
protocol AuthBackendImplementation: Sendable {
    func post<T: AuthRPCRequest>(withRequest request: T) async throws -> T.Response
//  func post(withRequest request: AuthRPCRequest,
//            response: AuthRPCResponse) async throws
}

@available(iOS 13, tvOS 13, macOS 15.0, macCatalyst 13, watchOS 7, *)
private final class AuthBackendRPCImplementation: AuthBackendImplementation {
  let rpcIssuer: AuthBackendRPCIssuer
   init(rpcIssuer: AuthBackendRPCIssuer?) {
    self.rpcIssuer = rpcIssuer ?? AuthBackendRPCIssuerImplementation()
  }

  /** @fn postWithRequest:response:callback:
      @brief Calls the RPC using HTTP POST.
      @remarks Possible error responses:
          @see FIRAuthInternalErrorCodeRPCRequestEncodingError
          @see FIRAuthInternalErrorCodeJSONSerializationError
          @see FIRAuthInternalErrorCodeNetworkError
          @see FIRAuthInternalErrorCodeUnexpectedErrorResponse
          @see FIRAuthInternalErrorCodeUnexpectedResponse
          @see FIRAuthInternalErrorCodeRPCResponseDecodingError
      @param request The request.
      @param response The empty response to be filled.
      @param callback The callback for both success and failure.
   */
    fileprivate func post<T: AuthRPCRequest>(withRequest request: T) async throws -> T.Response {
        // Upstream 13.3.0 (#17103): say which identity provider parameters were empty or sent,
        // never their values.
        let verifyAssertionRequest = request as? VerifyAssertionRequest
        if let warning = verifyAssertionRequest?.emptyPostBodyParametersWarning {
            AuthLog.logWarning(code: "I-AUT000036", message: warning)
        }
        let response: T.Response
        do {
            response = try await post3(withRequest: request)
        } catch {
            if let verifyAssertionRequest {
                AuthLog.logDebug(code: "I-AUT000037",
                                 message: verifyAssertionRequest.failureSummary(for: error))
            }
            throw error
        }
        
        if let auth = request.requestConfiguration.auth,
           let mfaError = AuthBackendRPCImplementation.generateMFAError(response: response,
                                                                        auth: auth) {
            throw mfaError
        } else if let error = AuthBackendRPCImplementation.phoneCredentialInUse(response: response) {
            throw error
        }
        return response
    }

  /// The "second factor required" error, if `response` is a sign-in that needs one.
  private class func generateMFAError(response: AuthRPCResponse, auth: Auth) -> Error? {
    guard let mfaResponse = response as? AuthMFAResponse,
          mfaResponse.idToken.isEmpty,
          let enrollments = mfaResponse.mfaInfo else {
      return nil
    }
    return AuthErrorUtils.secondFactorRequiredError(
      pendingCredential: mfaResponse.mfaPendingCredential,
      hints: enrollments.compactMap(MultiFactorInfo.info(for:)),
      auth: auth
    )
  }

  #if os(iOS)
    // Check whether or not the successful response is actually the special case phone
    // auth flow that returns a temporary proof and phone number.
    private class func phoneCredentialInUse(response: AuthRPCResponse) -> Error? {
      if let phoneAuthResponse = response as? VerifyPhoneNumberResponse,
         let phoneNumber = phoneAuthResponse.phoneNumber,
         phoneNumber.count > 0,
         let temporaryProof = phoneAuthResponse.temporaryProof,
         temporaryProof.count > 0 {
        let credential = PhoneAuthCredential(withTemporaryProof: temporaryProof,
                                             phoneNumber: phoneNumber)
        return AuthErrorUtils.credentialAlreadyInUseError(message: nil,
                                                          credential: credential,
                                                          email: nil)
      } else {
        return nil
      }
    }
  #else
    private class func phoneCredentialInUse(response: AuthRPCResponse) -> Error? {
      return nil
    }
  #endif

  /** @fn postWithRequest:response:callback:
      @brief Calls the RPC using HTTP POST.
      @remarks Possible error responses:
          @see FIRAuthInternalErrorCodeRPCRequestEncodingError
          @see FIRAuthInternalErrorCodeJSONSerializationError
          @see FIRAuthInternalErrorCodeNetworkError
          @see FIRAuthInternalErrorCodeUnexpectedErrorResponse
          @see FIRAuthInternalErrorCodeUnexpectedResponse
          @see FIRAuthInternalErrorCodeRPCResponseDecodingError
      @param request The request.
      @param response The empty response to be filled.
      @param callback The callback for both success and failure.
   */
//    fileprivate func post(withRequest request: AuthRPCRequest,
//                          response: AuthRPCResponse) async throws {
//        var bodyData: Data?
//        if request.containsPostBody() {
//            do {
//                // TODO: Can unencodedHTTPRequestBody ever throw?
//                // They don't today, but there are a few fatalErrors that might better be implemented as
//                // thrown errors.. Although perhaps the case of 'containsPostBody' returning false could
//                // perhaps be modeled differently so that the failing unencodedHTTPRequestBody could only
//                // be called when a body exists...
//                let postBody = try request.unencodedHTTPRequestBody()
//                var JSONWritingOptions: JSONSerialization.WritingOptions = .init(rawValue: 0)
//#if DEBUG
//                JSONWritingOptions = JSONSerialization.WritingOptions.prettyPrinted
//#endif
//                
//                guard JSONSerialization.isValidJSONObject(postBody) else {
//                    throw AuthErrorUtils.JSONSerializationErrorForUnencodableType()
//                }
//                bodyData = try? JSONSerialization.data(
//                    withJSONObject: postBody,
//                    options: JSONWritingOptions
//                )
//                if bodyData == nil {
//                    // This is an untested case. This happens exclusively when there is an error in the
//                    // framework implementation of dataWithJSONObject:options:error:. This shouldn't normally
//                    // occur as isValidJSONObject: should return NO in any case we should encounter an error.
//                    throw AuthErrorUtils.JSONSerializationErrorForUnencodableType()
//                }
//            } catch {
//                throw AuthErrorUtils.RPCRequestEncodingError(underlyingError: error)
//            }
//        }
//        let data: Data
//        do {
//            data = try await rpcIssuer
//                .asyncPostToURL(withRequest: request, body: bodyData, contentType: "application/json")
//        } catch {
//            throw AuthErrorUtils.networkError(underlyingError: error)
//        }
//        
//        // Try to decode the HTTP response data which may contain either a
//        // successful response or error message.
//        let dictionary: [String: Any]
//        do {
//            let rawDecode = try JSONSerialization.jsonObject(
//                with: data,
//                options: .mutableLeaves
//            )
//            guard let decodedDictionary = rawDecode as? [String: Any] else {
//                throw AuthErrorUtils.unexpectedResponse(deserializedResponse: rawDecode)
//            }
//            dictionary = decodedDictionary
//        } catch {
//            print("JSON ERR", error)
//            // This is supposed to be a "successful" response, but we couldn't
//            // deserialize the body.
//            throw AuthErrorUtils.unexpectedResponse(data: data, underlyingError: error)
//        }
//        
//        do {
//            try response.setFields(dictionary: dictionary)
//        } catch {
//            print("CAN't SET FIELDS")
//            throw AuthErrorUtils
//                .RPCResponseDecodingError(deserializedResponse: dictionary, underlyingError: error)
//        }
//        
//        // In case returnIDPCredential of a verifyAssertion request is set to
//        // @YES, the server may return a 200 with a response that may contain a
//        // server error.
//        if let verifyAssertionRequest = request as? VerifyAssertionRequest,
//           verifyAssertionRequest.returnIDPCredential,
//           let errorMessage = dictionary["errorMessage"] as? String,
//           let clientError = AuthBackendRPCImplementation.clientError(
//            withServerErrorMessage: errorMessage,
//            errorDictionary: dictionary,
//            response: response,
//            error: nil
//           ) {
//            throw clientError
//        }
//        
//        // At this point we either have an error with successfully decoded
//        // details in the body, or we have a response which must pass further
//        // validation before we know it's truly successful. We deal with the
//        // case where we have an error with successfully decoded error details
//        // first:
////        if error != nil {
////            if let errorDictionary = dictionary["error"] as? [String: Any] {
////                if let errorMessage = errorDictionary["message"] as? String {
////                    if let clientError = AuthBackendRPCImplementation.clientError(
////                        withServerErrorMessage: errorMessage,
////                        errorDictionary: errorDictionary,
////                        response: response,
////                        error: error
////                    ) {
////                        callback(clientError)
////                        return
////                    }
////                }
////                // Not a message we know, return the message directly.
////                callback(AuthErrorUtils.unexpectedErrorResponse(
////                    deserializedResponse: errorDictionary,
////                    underlyingError: error
////                ))
////                return
////            }
////            // No error message at all, return the decoded response.
////            callback(AuthErrorUtils
////                .unexpectedErrorResponse(deserializedResponse: dictionary, underlyingError: error))
////            return
////        }
//        
//        // Finally, we try to populate the response object with the JSON
//        // values.
//
//            
//  }
    
    
    fileprivate func post3<T: AuthRPCRequest>(withRequest request: T) async throws -> T.Response {
        let bodyData: Data?
        if request.containsPostBody() {
            do {
                let encoder = JSONEncoder()
                bodyData = try encoder.encode(request)
            } catch {
                throw AuthErrorUtils.RPCRequestEncodingError(underlyingError: error)
            }
        } else {
            bodyData = nil
        }
        let data: Data
        do {
            data = try await rpcIssuer
                .asyncPostToURL(withRequest: request, body: bodyData, contentType: "application/json")
        } catch {
            throw AuthErrorUtils.networkError(underlyingError: error)
        }

        let decoder = JSONDecoder()

        // First, check if the body is a server error envelope of the form
        // `{"error": {"message": "...", "errors": [...]}}` and translate it to
        // a Firebase Auth error before attempting to decode the success type.
        if let envelope = try? decoder.decode(ServerErrorEnvelope.self, from: data) {
            let errorDictionary: [String: Any] = {
                guard let underlyingErrors = envelope.error.errors else { return [:] }
                return ["errors": underlyingErrors.map { ["reason": $0.reason] }]
            }()
            if let clientError = AuthBackendRPCImplementation.clientError(
                withServerErrorMessage: envelope.error.message,
                errorDictionary: errorDictionary,
                responseType: T.Response.self,
                error: nil
            ) {
                throw clientError
            }
            // No specific mapping; surface as an unexpected error response.
            throw AuthErrorUtils.unexpectedErrorResponse(
                deserializedResponse: envelope.error.message
            )
        }

        do {
            // Try to decode the HTTP response data which may contain either a
            // successful response or error message.
            let response = try decoder.decode(T.Response.self, from: data)
            return response
        } catch {
            // In case returnIDPCredential of a verifyAssertion request is set to
            // @YES, the server may return a 200 with a response that may contain a
            // server error.
            if let verifyAssertionRequest = request as? VerifyAssertionRequest,
               verifyAssertionRequest.returnIDPCredential,
               let response = try? decoder.decode(ErrorMessageResponse.self, from: data),
               let clientError = AuthBackendRPCImplementation.clientError(
                withServerErrorMessage: response.errorMessage,
                errorDictionary: [:],
                responseType: T.Response.self,
                error: nil
               ) {
                throw clientError
            }
            throw error
        }
        
        // XXX TODO
//        if let verifyAssertionRequest = request as? VerifyAssertionRequest,
//           verifyAssertionRequest.returnIDPCredential,
//           let errorMessage = dictionary["errorMessage"] as? String,
//           let clientError = AuthBackendRPCImplementation.clientError(
//            withServerErrorMessage: errorMessage,
//            errorDictionary: dictionary,
//            response: response,
//            error: nil
//           ) {
//            throw clientError
//        }
        
//        return response
        
    }


    private static func splitStringAtFirstColon(_ input: String) -> (before: String, after: String) {
      guard let colonIndex = input.firstIndex(of: ":") else {
        return (input, "")
      }
      let before = String(input[..<colonIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
      let after = String(input[input.index(after: colonIndex)...])
        .trimmingCharacters(in: .whitespacesAndNewlines)
      return (before, after)
    }

    private class func clientError<T: AuthRPCResponse>(withServerErrorMessage serverErrorMessage: String,
                                                       errorDictionary: [String: Any],
                                                       responseType: T.Type,
                                                       error: Error?) -> Error? {
    // Split at the first colon only: details can contain colons (blocking
    // functions send JSON).
    let (shortErrorMessage, serverDetailErrorMessage) = splitStringAtFirstColon(serverErrorMessage)
    switch shortErrorMessage {
    case "USER_NOT_FOUND": return AuthErrorUtils
      .userNotFoundError(message: serverDetailErrorMessage)
    case "MISSING_CONTINUE_URI": return AuthErrorUtils
      .missingContinueURIError(message: serverDetailErrorMessage)
    // "INVALID_IDENTIFIER" can be returned by createAuthURI RPC. Considering email addresses are
    //  currently the only identifiers, we surface the FIRAuthErrorCodeInvalidEmail error code in this
    //  case.
    case "INVALID_IDENTIFIER": return AuthErrorUtils
      .invalidEmailError(message: serverDetailErrorMessage)
    case "INVALID_ID_TOKEN": return AuthErrorUtils
      .invalidUserTokenError(message: serverDetailErrorMessage)
    case "CREDENTIAL_TOO_OLD_LOGIN_AGAIN": return AuthErrorUtils
      .requiresRecentLoginError(message: serverDetailErrorMessage)
    case "EMAIL_EXISTS": return AuthErrorUtils
      .emailAlreadyInUseError(email: nil)
    case "OPERATION_NOT_ALLOWED": return AuthErrorUtils
      .operationNotAllowedError(message: serverDetailErrorMessage)
    case "PASSWORD_LOGIN_DISABLED": return AuthErrorUtils
      .operationNotAllowedError(message: serverDetailErrorMessage)
    case "USER_DISABLED": return AuthErrorUtils
      .userDisabledError(message: serverDetailErrorMessage)
    case "INVALID_EMAIL": return AuthErrorUtils
      .invalidEmailError(message: serverDetailErrorMessage)
    case "EXPIRED_OOB_CODE": return AuthErrorUtils
      .expiredActionCodeError(message: serverDetailErrorMessage)
    case "INVALID_OOB_CODE": return AuthErrorUtils
      .invalidActionCodeError(message: serverDetailErrorMessage)
    case "INVALID_MESSAGE_PAYLOAD": return AuthErrorUtils
      .invalidMessagePayloadError(message: serverDetailErrorMessage)
    case "INVALID_SENDER": return AuthErrorUtils
      .invalidSenderError(message: serverDetailErrorMessage)
    case "INVALID_RECIPIENT_EMAIL": return AuthErrorUtils
      .invalidRecipientEmailError(message: serverDetailErrorMessage)
    case "WEAK_PASSWORD": return AuthErrorUtils
      .weakPasswordError(serverResponseReason: serverDetailErrorMessage)
    case "PASSWORD_DOES_NOT_MEET_REQUIREMENTS": return AuthErrorUtils
      .passwordDoesNotMeetRequirementsError(message: serverDetailErrorMessage)
    case "INVALID_HOSTING_LINK_DOMAIN": return AuthErrorUtils
      .invalidHostingLinkDomainError(message: serverDetailErrorMessage)
    case "TOO_MANY_ATTEMPTS_TRY_LATER": return AuthErrorUtils
      .tooManyRequestsError(message: serverDetailErrorMessage)
    case "EMAIL_NOT_FOUND": return AuthErrorUtils
      .userNotFoundError(message: serverDetailErrorMessage)
    case "MISSING_EMAIL": return AuthErrorUtils
      .missingEmailError(message: serverDetailErrorMessage)
    case "MISSING_IOS_BUNDLE_ID": return AuthErrorUtils
      .missingIosBundleIDError(message: serverDetailErrorMessage)
    case "MISSING_ANDROID_PACKAGE_NAME": return AuthErrorUtils
      .missingAndroidPackageNameError(message: serverDetailErrorMessage)
    case "UNAUTHORIZED_DOMAIN": return AuthErrorUtils
      .unauthorizedDomainError(message: serverDetailErrorMessage)
    case "INVALID_CONTINUE_URI": return AuthErrorUtils
      .invalidContinueURIError(message: serverDetailErrorMessage)
    case "INVALID_PASSWORD": return AuthErrorUtils
      .wrongPasswordError(message: serverDetailErrorMessage)
    case "INVALID_IDP_RESPONSE": return AuthErrorUtils
      .invalidCredentialError(message: serverDetailErrorMessage)
    case "INVALID_PENDING_TOKEN": return AuthErrorUtils
      .invalidCredentialError(message: serverDetailErrorMessage)
    case "INVALID_CUSTOM_TOKEN": return AuthErrorUtils
      .invalidCustomTokenError(message: serverDetailErrorMessage)
    case "CREDENTIAL_MISMATCH": return AuthErrorUtils
      .customTokenMismatchError(message: serverDetailErrorMessage)
    case "INVALID_PHONE_NUMBER": return AuthErrorUtils
      .invalidPhoneNumberError(message: serverDetailErrorMessage)
    case "QUOTA_EXCEEDED": return AuthErrorUtils
      .quotaExceededError(message: serverDetailErrorMessage)
    case "APP_NOT_VERIFIED": return AuthErrorUtils
      .appNotVerifiedError(message: serverDetailErrorMessage)
    case "CAPTCHA_CHECK_FAILED": return AuthErrorUtils
      .captchaCheckFailedError(message: serverDetailErrorMessage)
    case "INVALID_APP_CREDENTIAL": return AuthErrorUtils
      .invalidAppCredential(message: serverDetailErrorMessage)
    case "MISSING_APP_CREDENTIAL": return AuthErrorUtils
      .missingAppCredential(message: serverDetailErrorMessage)
    case "INVALID_CODE": return AuthErrorUtils
      .invalidVerificationCodeError(message: serverDetailErrorMessage)
    case "INVALID_SESSION_INFO": return AuthErrorUtils
      .invalidVerificationIDError(message: serverDetailErrorMessage)
    case "SESSION_EXPIRED": return AuthErrorUtils
      .sessionExpiredError(message: serverDetailErrorMessage)
    case "ADMIN_ONLY_OPERATION": return AuthErrorUtils
      .error(code: AuthErrorCode.adminRestrictedOperation, message: serverDetailErrorMessage)
    case "BLOCKING_FUNCTION_ERROR_RESPONSE": return AuthErrorUtils
      .blockingCloudFunctionServerResponse(message: serverDetailErrorMessage)
    case "EMAIL_CHANGE_NEEDS_VERIFICATION": return AuthErrorUtils
      .error(code: AuthErrorCode.emailChangeNeedsVerification, message: serverDetailErrorMessage)
    case "INVALID_MFA_PENDING_CREDENTIAL": return AuthErrorUtils
      .error(code: AuthErrorCode.invalidMultiFactorSession, message: serverDetailErrorMessage)
    case "INVALID_PROVIDER_ID": return AuthErrorUtils
      .invalidProviderIDError(message: serverDetailErrorMessage)
    case "MFA_ENROLLMENT_NOT_FOUND": return AuthErrorUtils
      .error(code: AuthErrorCode.multiFactorInfoNotFound, message: serverDetailErrorMessage)
    case "MISSING_CLIENT_IDENTIFIER": return AuthErrorUtils
      .missingClientIdentifierError(message: serverDetailErrorMessage)
    case "MISSING_IOS_APP_TOKEN": return AuthErrorUtils
      .missingAppTokenError(underlyingError: nil)
    case "MISSING_MFA_ENROLLMENT_ID": return AuthErrorUtils
      .error(code: AuthErrorCode.missingMultiFactorInfo, message: serverDetailErrorMessage)
    case "MISSING_MFA_PENDING_CREDENTIAL": return AuthErrorUtils
      .error(code: AuthErrorCode.missingMultiFactorSession, message: serverDetailErrorMessage)
    case "MISSING_OR_INVALID_NONCE": return AuthErrorUtils
      .missingOrInvalidNonceError(message: serverDetailErrorMessage)
    case "SECOND_FACTOR_EXISTS": return AuthErrorUtils
      .error(code: AuthErrorCode.secondFactorAlreadyEnrolled, message: serverDetailErrorMessage)
    case "SECOND_FACTOR_LIMIT_EXCEEDED": return AuthErrorUtils
      .error(
        code: AuthErrorCode.maximumSecondFactorCountExceeded,
        message: serverDetailErrorMessage
      )
    case "TENANT_ID_MISMATCH": return AuthErrorUtils
      .tenantIDMismatchError()
    case "TOKEN_EXPIRED": return AuthErrorUtils
      .userTokenExpiredError(message: serverDetailErrorMessage)
    case "UNSUPPORTED_FIRST_FACTOR": return AuthErrorUtils
      .error(code: AuthErrorCode.unsupportedFirstFactor, message: serverDetailErrorMessage)
    case "UNSUPPORTED_TENANT_OPERATION": return AuthErrorUtils
      .unsupportedTenantOperationError()
    case "UNVERIFIED_EMAIL": return AuthErrorUtils
      .error(code: AuthErrorCode.unverifiedEmail, message: serverDetailErrorMessage)
    case "FEDERATED_USER_ID_ALREADY_LINKED":
        return AuthErrorUtils.credentialAlreadyInUseError(
            message: serverDetailErrorMessage, credential: nil, email: nil
        )
//      guard let verifyAssertion = responseType == as? VerifyAssertionResponse else {
//        return AuthErrorUtils.credentialAlreadyInUseError(
//          message: serverDetailErrorMessage, credential: nil, email: nil
//        )
//      }
//      let credential = OAuthCredential(withVerifyAssertionResponse: verifyAssertion)
//      let email = verifyAssertion.email
//      return AuthErrorUtils.credentialAlreadyInUseError(
//        message: serverDetailErrorMessage, credential: credential, email: email
//      )

    default:
      if let underlyingErrors = errorDictionary["errors"] as? [[String: String]] {
        for underlyingError in underlyingErrors {
          if let reason = underlyingError["reason"] {
            if reason.starts(with: "keyInvalid") {
              return AuthErrorUtils.invalidAPIKeyError()
            }
            if underlyingError["reason"] == "ipRefererBlocked" {
              return AuthErrorUtils.appNotAuthorizedError()
            }
          }
        }
      }
    }
    return nil
  }
}
