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
import Crypto
/**
 @brief Utility class for constructing OAuth Sign In credentials.
 */
@available(iOS 13, tvOS 13, macOS 15.0, macCatalyst 13, watchOS 7, *)
public struct OAuthProvider: FederatedAuthProvider, Sendable {
  public static let id = "OAuth"

  /** @property scopes
      @brief Array used to configure the OAuth scopes.
   */
  public var scopes: [String]

  /** @property customParameters
      @brief Dictionary used to configure the OAuth custom parameters.
   */
  public var customParameters: [String: String]

  /** @property providerID
      @brief The provider ID indicating the specific OAuth provider this OAuthProvider instance
            represents.
   */
  public let providerID: String

  /**
      @param providerID The provider ID of the IDP for which this auth provider instance will be
          configured.
      @return An instance of `OAuthProvider` corresponding to the specified provider ID.
   */
   public static func provider(providerID: AuthProviderID) -> OAuthProvider {
    return OAuthProvider(providerID: providerID.rawValue, auth: Auth.auth())
  }

  /**
      @param providerID The provider ID of the IDP for which this auth provider instance will be
          configured.
      @param auth The auth instance to be associated with the `OAuthProvider` instance.
      @return An instance of `OAuthProvider` corresponding to the specified provider ID.
   */
   public static func provider(providerID: AuthProviderID, auth: Auth) -> OAuthProvider {
    return OAuthProvider(providerID: providerID.rawValue, auth: auth)
  }

  /**
      @param providerID The provider ID of the IDP for which this auth provider instance will be
          configured.
      @return An instance of `OAuthProvider` corresponding to the specified provider ID.
   */
   public init(providerID: AuthProviderID, auth: Auth = Auth.auth()) {
    self.init(providerID: providerID.rawValue, auth: auth)
  }

  /**
      @param providerID The provider ID of the IDP for which this auth provider instance will be
          configured.
      @param auth The auth instance to be associated with the `OAuthProvider` instance.
      @return An instance of `OAuthProvider` corresponding to the specified provider ID.
   */
   public init(providerID: String, auth: Auth = Auth.auth()) {
    // Sign in with Apple is allowed: on Apple platforms it signs in with the native sheet,
    // elsewhere through the web page.
    if auth.requestConfiguration.emulatorHostAndPort == nil,
       providerID == FacebookAuthProvider.id {
      fatalError("Sign in with Facebook is not supported via generic IDP; the Facebook TOS " +
        "dictate that you must use the Facebook iOS SDK for Facebook login.")
    }
    self.auth = auth
    self.providerID = providerID
    // Upstream starts with [""], which sends an empty "scopes=", and a scope appended to it
    // as ",scope".
    scopes = []
    customParameters = [:]

    if let clientID = auth.app?.options.clientID {
      let reverseClientIDScheme = clientID.components(separatedBy: ".").reversed()
        .joined(separator: ".")
      if let urlTypes = auth.mainBundleUrlTypes,
         AuthWebUtils.isCallbackSchemeRegistered(forCustomURLScheme: reverseClientIDScheme,
                                                 urlTypes: urlTypes) {
        callbackScheme = reverseClientIDScheme
        usingClientIDScheme = true
        return
      }
    }
    usingClientIDScheme = false
    if let appID = auth.app?.options.googleAppID {
      callbackScheme = "app-\(appID.replacingOccurrences(of: ":", with: "-"))"
    } else {
      fatalError("Missing googleAppID for constructing callbackScheme")
    }
  }

  /**
      @brief Creates an `AuthCredential` for the OAuth 2 provider identified by provider ID, ID
          token, and access token.

      @param providerID The provider ID associated with the Auth credential being created.
      @param idToken The IDToken associated with the Auth credential being created.
      @param accessToken The access token associated with the Auth credential be created, if
          available.
      @return A `AuthCredential` for the specified provider ID, ID token and access token.
   */
  
  public static func credential(providerID: AuthProviderID,
                                idToken: String,
                                accessToken: String? = nil) -> OAuthCredential {
    return OAuthCredential(withProviderID: providerID.rawValue, idToken: idToken,
                           accessToken: accessToken)
  }

  /**
      @brief Creates an `AuthCredential` for the OAuth 2 provider identified by provider ID using
        an ID token.

      @param providerID The provider ID associated with the Auth credential being created.
      @param accessToken The access token associated with the Auth credential be created
      @return An `AuthCredential`.
   */
  
  public static func credential(providerID: AuthProviderID,
                                accessToken: String) -> OAuthCredential {
    return OAuthCredential(withProviderID: providerID.rawValue, accessToken: accessToken)
  }

  /**
      @brief Creates an `AuthCredential` for that OAuth 2 provider identified by provider ID, ID
          token, raw nonce, and access token.

      @param providerID The provider ID associated with the Auth credential being created.
      @param idToken The IDToken associated with the Auth credential being created.
      @param rawNonce The raw nonce associated with the Auth credential being created.
      @param accessToken The access token associated with the Auth credential be created, if
          available.
      @return A `AuthCredential` for the specified provider ID, ID token and access token.
   */
  
  public static func credential(providerID: AuthProviderID, idToken: String,
                                rawNonce: String,
                                accessToken: String? = nil) -> OAuthCredential {
    return OAuthCredential(
      withProviderID: providerID.rawValue,
      idToken: idToken,
      rawNonce: rawNonce,
      accessToken: accessToken
    )
  }


  #if os(iOS)
    /// Used to obtain an auth credential via a mobile web flow.
    ///
    /// This method is available on iOS only.
    /// - Parameter uiDelegate: An optional UI delegate used to present the mobile web flow.
    @MainActor
    public func credential(with uiDelegate: AuthUIDelegate?) async throws -> AuthCredential {
      if providerID == AuthProviderID.apple.rawValue {
        return try await AppleSignInSheet.credential(scopes: scopes)
      }
      guard AuthWebUtils.isCallbackSchemeRegistered(forCustomURLScheme: callbackScheme,
                                                    urlTypes: auth.mainBundleUrlTypes ?? []) else {
        fatalError(
          "Please register custom URL scheme \(callbackScheme) in the app's Info.plist file."
        )
      }
      let eventID = AuthWebUtils.randomString(withLength: 43)
      let sessionID = AuthWebUtils.randomString(withLength: 43)
      let identity = AuthWebAppIdentity.urlScheme(appIdentifier: Bundle.main.bundleIdentifier ?? "")
      guard let headfulLiteURL = try await getHeadfulLiteUrl(eventID: eventID,
                                                            sessionID: sessionID,
                                                            identity: identity) else {
        throw AuthErrorUtils.webSignInUserInteractionFailure(reason: "Invalid sign-in URL")
      }
      let callbackScheme = self.callbackScheme
      let callbackURL = try await auth.authURLPresenter.present(
        headfulLiteURL,
        uiDelegate: uiDelegate
      ) { callbackURL in
        AuthWebUtils.isExpectedCallbackURL(callbackURL,
                                           eventID: eventID,
                                           authType: "signInWithRedirect",
                                           callbackScheme: callbackScheme)
      }
      let (oAuthResponseURLString, error) = oAuthResponseForURL(url: callbackURL)
      if let error {
        throw error
      }
      guard let oAuthResponseURLString else {
        fatalError(
          "FirebaseAuth Internal Error: Both error and oAuthResponseURLString return are nil"
        )
      }
      return OAuthCredential(withProviderID: providerID,
                             sessionID: sessionID,
                             OAuthResponseURLString: oAuthResponseURLString)
    }
  #endif

  /// Gets a credential by showing Firebase's sign-in page for the provider with `presenter`, or
  /// with `Auth.webPresenter`, or with the platform's default (see `AuthWebPresenter`).
  ///
  /// Sign in with Apple uses the native sheet on Apple platforms instead.
  public func credential(presenter: (any AuthWebPresenter)? = nil) async throws
    -> AuthCredential {
    #if canImport(AuthenticationServices) && (os(iOS) || os(macOS) || os(tvOS) || os(visionOS))
      if providerID == AuthProviderID.apple.rawValue {
        return try await AppleSignInSheet.credential(scopes: scopes)
      }
    #endif
    guard let presenter = presenter ?? auth.webPresenter ?? Auth.platformWebPresenter else {
      throw AuthErrorUtils.webSignInUserInteractionFailure(
        reason: "No AuthWebPresenter: set Auth.webPresenter, as there's no default on this platform"
      )
    }
    guard let identity = auth.webAppIdentity ?? Auth.platformWebAppIdentity(for: auth) else {
      throw AuthErrorUtils.webSignInUserInteractionFailure(
        reason: "No AuthWebAppIdentity: set Auth.webAppIdentity, as it can't be found on this platform"
      )
    }
    let eventID = AuthWebUtils.randomString(withLength: 43)
    let sessionID = AuthWebUtils.randomString(withLength: 43)
    guard let url = try await getHeadfulLiteUrl(eventID: eventID, sessionID: sessionID,
                                                identity: identity) else {
      throw AuthErrorUtils.webSignInUserInteractionFailure(reason: "Invalid sign-in URL")
    }
    let callbackScheme = identity.callbackScheme(
      clientIDScheme: usingClientIDScheme ? callbackScheme : nil,
      appID: auth.app?.options.googleAppID ?? ""
    )
    let callbackURL = try await presenter.present(url, callbackScheme: callbackScheme)
    guard let callback = AuthWebCallback(callbackURL, callbackScheme: callbackScheme) else {
      throw AuthErrorUtils.webSignInUserInteractionFailure(
        reason: "Unexpected callback URL: \(callbackURL.scheme ?? "")://\(callbackURL.host ?? "")"
      )
    }
    let response = try callback.response(eventID: eventID, authType: "signInWithRedirect")
    return OAuthCredential(withProviderID: providerID, sessionID: sessionID,
                           OAuthResponseURLString: response)
  }

  /** @fn appleCredentialWithIDToken:rawNonce:fullName:
   *  @brief Creates an `AuthCredential` for the Sign in with Apple OAuth 2 provider identified by ID
   * token, raw nonce, and full name. This method is specific to the Sign in with Apple OAuth 2
   * provider as this provider requires the full name to be passed explicitly.
   *
   *  @param idToken The IDToken associated with the Sign in with Apple Auth credential being created.
   *  @param rawNonce The raw nonce associated with the Sign in with Apple Auth credential being
   * created.
   *  @param fullName The full name associated with the Sign in with Apple Auth credential being
   * created.
   *  @return An `AuthCredential`.
   */
  
  public static func appleCredential(withIDToken idToken: String,
                                     rawNonce: String?,
                                     fullName: PersonNameComponents?) -> OAuthCredential {
    return OAuthCredential(withProviderID: AuthProviderID.apple.rawValue,
                           idToken: idToken,
                           rawNonce: rawNonce,
                           fullName: fullName)
  }

  // MARK: - Private Methods

  /** @fn OAuthResponseForURL:error:
      @brief Parses the redirected URL and returns a string representation of the OAuth response URL.
      @param URL The url to be parsed for an OAuth response URL.
      @param error The error that occurred if any.
      @return The OAuth response if successful.
   */
  private func oAuthResponseForURL(url: URL) -> (String?, Error?) {
    var urlQueryItems = AuthWebUtils.dictionary(withHttpArgumentsString: url.query)
    if let item = urlQueryItems["deep_link_id"],
       let deepLinkURL = URL(string: item) {
      urlQueryItems = AuthWebUtils.dictionary(withHttpArgumentsString: deepLinkURL.query)
      if let queryItemLink = urlQueryItems["link"] {
        return (queryItemLink, nil)
      }
    }
    if let errorData = urlQueryItems["firebaseError"]?.data(using: .utf8) {
      do {
        let error = try JSONSerialization.jsonObject(with: errorData) as? [String: Any]
        let code = (error?["code"] as? String) ?? "missing code"
        let message = (error?["message"] as? String) ?? "missing message"
        return (nil, AuthErrorUtils.urlResponseError(code: code, message: message))
      } catch {
        return (nil, AuthErrorUtils.JSONSerializationError(underlyingError: error))
      }
    }
    return (nil, AuthErrorUtils.webSignInUserInteractionFailure(
      reason: "SignIn failed with unparseable firebaseError"
    ))
  }

  /** @fn getHeadfulLiteURLWithEventID
      @brief Constructs a URL used for opening a headful-lite flow using a given event
          ID and session ID.
      @param eventID The event ID used for this purpose.
      @param sessionID The session ID used when completing the headful lite flow.
      @param completion The callback invoked after the URL has been constructed or an error
          has been encountered.
   */
  private func getHeadfulLiteUrl(eventID: String,
                                 sessionID: String,
                                 identity: AuthWebAppIdentity) async throws -> URL? {
      let authDomain = try await AuthWebUtils
          .fetchAuthDomain(withRequestConfiguration: auth.requestConfiguration)
      let clientID = auth.app?.options.clientID
      let appID = auth.app?.options.googleAppID
      let apiKey = auth.requestConfiguration.apiKey
      let tenantID = auth.tenantID
      let appCheck = auth.requestConfiguration.appCheck

        // Build the query from items, so every value is escaped: values such as custom
        // parameters can contain '&' and '='.
        var queryItems = [URLQueryItem(name: "apiKey", value: apiKey),
                          URLQueryItem(name: "authType", value: "signInWithRedirect"),
                          URLQueryItem(name: "sessionId", value: hash(forString: sessionID)),
                          URLQueryItem(name: "v", value: AuthBackend.authUserAgent()),
                          URLQueryItem(name: "eventId", value: eventID),
                          URLQueryItem(name: "providerId", value: providerID)]
        queryItems += Self.identityQueryItems(identity, clientID: usingClientIDScheme ? clientID : nil,
                                              appID: appID)
        if let tenantID {
          queryItems.append(URLQueryItem(name: "tid", value: tenantID))
        }
        if !scopes.isEmpty {
          queryItems.append(URLQueryItem(name: "scopes", value: scopes.joined(separator: ",")))
        }
        if !customParameters.isEmpty {
          do {
            let customParametersJSONData = try JSONSerialization
              .data(withJSONObject: customParameters)
            let rawJson = String(decoding: customParametersJSONData, as: UTF8.self)
            queryItems.append(URLQueryItem(name: "customParameters", value: rawJson))
          } catch {
              throw AuthErrorUtils.JSONSerializationError(underlyingError: error)
          }
        }
        if let languageCode = auth.requestConfiguration.languageCode {
          queryItems.append(URLQueryItem(name: "hl", value: languageCode))
        }
        let urlString = auth.requestConfiguration.emulatorHostAndPort != nil
          ? "http://\(authDomain)/emulator/auth/handler"
          : "https://\(authDomain)/__/auth/handler"
        var components = URLComponents(string: urlString)
        components?.queryItems = queryItems
        // URLComponents leaves '+' alone, which servers read as a space.
        if let percentEncodedQuery = components?.percentEncodedQuery {
          components?.percentEncodedQuery = percentEncodedQuery.replacingOccurrences(
            of: "+",
            with: "%2B"
          )
        }
        if let appCheck {
          let tokenResult = await appCheck.getToken(forcingRefresh: false)
          if let error = tokenResult.error {
            AuthLog.logWarning(code: "I-AUT000018",
                               message: "Error getting App Check token; using placeholder " +
                                 "token instead. Error: \(error)")
          }
          let appCheckTokenFragment = "fac=\(tokenResult.token)"
          components?.fragment = appCheckTokenFragment
        }
      return components?.url
  }

  /// How the page identifies the app, which decides where it sends the user back:
  /// - URL schemes: `ibi` (any identifier; the page checks the client ID or app ID) and the
  ///   OAuth client ID (when its reversed form is the scheme) or else the Firebase app ID.
  /// - Android: `apn` and `sha1Cert`, which the page checks against the project's Android apps,
  ///   and `publicKey`, whose presence makes the page open the app's `genericidp` activity
  ///   (without encrypting the result) rather than going through Google Play services.
  static func identityQueryItems(_ identity: AuthWebAppIdentity, clientID: String?,
                                 appID: String?) -> [URLQueryItem] {
    switch identity {
    case let .urlScheme(appIdentifier):
      var items = [URLQueryItem(name: "ibi", value: appIdentifier)]
      if let clientID {
        items.append(URLQueryItem(name: "clientId", value: clientID))
      } else if let appID {
        items.append(URLQueryItem(name: "appId", value: appID))
      }
      return items
    case let .android(packageName, sha1Certificate):
      let sha1 = sha1Certificate.replacingOccurrences(of: ":", with: "").lowercased()
      return [URLQueryItem(name: "apn", value: packageName),
              URLQueryItem(name: "sha1Cert", value: sha1),
              URLQueryItem(name: "publicKey", value: "unused")]
    }
  }

  /** @fn hashforString:
      @brief Returns the SHA256 hash representation of a given string object.
      @param string The string for which a SHA256 hash is desired.
      @return An hexadecimal string representation of the SHA256 hash.
   */
  private func hash(forString string: String) -> String {
    guard let sessionIdData = string.data(using: .utf8) as? NSData else {
      fatalError("FirebaseAuth Internal error: Failed to create hash for sessionID")
    }
      let sha256 = SHA256.hash(data: sessionIdData)
    var hexString = ""
      for byte in sha256 {
      hexString += String(format: "%02x", byte)
    }
    return hexString
  }

  private let auth: Auth
  private let callbackScheme: String
  private let usingClientIDScheme: Bool
}
