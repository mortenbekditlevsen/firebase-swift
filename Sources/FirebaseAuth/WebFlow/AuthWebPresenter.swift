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

/// Shows Firebase's sign-in page for providers without a native SDK (Microsoft, GitHub, Yahoo,
/// generic OIDC and SAML providers…) and returns where the page sends the user when they're done.
///
/// `OAuthProvider` builds the page's URL, and checks and uses the URL returned. Set your own in
/// `Auth.webPresenter`, or pass one to `signIn(with:presenter:)`, where there's no default or to
/// show the page differently:
///
/// - Apple platforms (iOS, macOS, Mac Catalyst): `WebAuthenticationSessionPresenter`, the
///   system's sign-in sheet (`ASWebAuthenticationSession`).
/// - Windows and Linux: `SystemBrowserPresenter`, the default browser. Register the URL scheme
///   with the OS, and pass the URLs the app is opened with to `Auth.canHandle(_:)`.
/// - Android: none, as opening a Custom Tab needs your Activity. Use a `SystemBrowserPresenter`
///   that opens the URL in a Custom Tab, and set `Auth.webAppIdentity` (see Docs/WebSignIn.md).
///
/// Sign in with Apple doesn't use the page on Apple platforms: the native sheet signs in.
public protocol AuthWebPresenter: Sendable {
  /// Shows `url` and returns the URL the page redirects to when it's done, whose scheme is
  /// `callbackScheme`.
  ///
  /// On Android the page opens the app's activity for `genericidp://firebase.auth` instead, with
  /// the result in the intent's extras: return that URL with the extras (`authType`, `eventId`,
  /// `link`, `firebaseError`) as query items.
  ///
  /// Throw `AuthErrorCode.webContextCancelled` if the user closes the page.
  func present(_ url: URL, callbackScheme: String) async throws -> URL
}

/// How Firebase's sign-in page identifies the app, which decides where it sends the user back.
public enum AuthWebAppIdentity: Sendable, Hashable {
  /// Back to a URL scheme: the reversed OAuth client ID, where the app registered it (Apple
  /// platforms), or else `app-<Firebase app ID, ":" replaced by "-">`. Firebase checks the client
  /// ID or the app ID, not `appIdentifier`, the bundle ID on Apple platforms.
  case urlScheme(appIdentifier: String)

  /// Back to the Android app's activity for `genericidp://firebase.auth`. Firebase checks that
  /// the project has an Android app with this package name and signing certificate's SHA-1
  /// (hexadecimal, with or without colons, as the Firebase console shows it).
  case android(packageName: String, sha1Certificate: String)

  /// The callback URL's scheme.
  func callbackScheme(clientIDScheme: String?, appID: String) -> String {
    switch self {
    case .urlScheme:
      return clientIDScheme ?? "app-" + appID.replacingOccurrences(of: ":", with: "-")
    case .android:
      return "genericidp"
    }
  }
}

/// The result in a callback URL from Firebase's sign-in page.
struct AuthWebCallback: Equatable {
  let authType: String?
  let eventID: String?
  /// The provider's response, which signs in: present unless the page failed.
  let link: String?
  /// The page's error, as JSON with `code` and `message`.
  let firebaseError: String?

  /// Reads either form:
  /// - URL schemes: `<scheme>://firebaseauth/link?deep_link_id=<https://<auth domain>/__/auth/
  ///   callback?authType=…&eventId=…&link=…>`, or `firebaseError=…` instead of `link`.
  /// - Android: `genericidp://firebase.auth/?authType=…&eventId=…&link=…`, the intent's extras.
  init?(_ url: URL, callbackScheme: String) {
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
          components.scheme?.lowercased() == callbackScheme.lowercased()
    else { return nil }
    let items: [String: String]
    switch (components.host, components.path) {
    case ("firebaseauth", "/link"):
      let outer = AuthWebUtils.dictionary(withHttpArgumentsString: url.query)
      guard let deepLink = outer["deep_link_id"].flatMap(URL.init(string:)) else { return nil }
      items = AuthWebUtils.dictionary(withHttpArgumentsString: deepLink.query)
    case ("firebase.auth", _):
      items = AuthWebUtils.dictionary(withHttpArgumentsString: url.query)
    default:
      return nil
    }
    authType = items["authType"]
    eventID = items["eventId"]
    link = items["link"]
    firebaseError = items["firebaseError"]
  }

  /// The provider's response, or the page's error.
  func response(eventID expectedEventID: String, authType expectedAuthType: String) throws
    -> String {
    guard eventID == expectedEventID, authType == expectedAuthType else {
      throw AuthErrorUtils.webSignInUserInteractionFailure(
        reason: "The sign-in page returned to another sign-in"
      )
    }
    if let firebaseError {
      let error = (try? JSONSerialization.jsonObject(with: Data(firebaseError.utf8)))
        as? [String: Any]
      let code = error?["code"] as? String ?? "missing code"
      let message = error?["message"] as? String ?? "missing message"
      throw AuthErrorUtils.urlResponseError(code: code, message: message)
    }
    guard let link else {
      throw AuthErrorUtils.webSignInUserInteractionFailure(
        reason: "The sign-in page returned neither a response nor an error"
      )
    }
    return link
  }
}
