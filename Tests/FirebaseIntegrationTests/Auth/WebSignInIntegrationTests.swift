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

import FirebaseAuth
import Foundation
import Synchronization
import Testing

/// Signing in through Firebase's sign-in page (`OAuthProvider` with an `AuthWebPresenter`)
/// against the Auth emulator, whose page answers in production's formats.
@Suite(.enabled(if: Emulators.auth != nil, "Needs the Auth emulator"), .timeLimit(.minutes(1)))
struct WebSignInIntegrationTests {
  /// Does what the emulator's sign-in page does when the user picks a new account: the provider's
  /// response is the page's URL with the claims as `id_token`, and it goes back to the app in the
  /// form the URL's identity asks for (`redirectToIos` and `redirectToAndroid` in the emulator's
  /// widget_ui.ts; on Android, the intent's extras as query items).
  final class EmulatorPage: AuthWebPresenter {
    let email: String
    init(email: String) { self.email = email }
    /// The query of the URL it was given, and the callback scheme.
    let seen = Mutex<(query: [String: String], scheme: String)?>(nil)

    func present(_ url: URL, callbackScheme: String) async throws -> URL {
      let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
      #expect(components.path == "/emulator/auth/handler")
      let query = Dictionary(
        (components.queryItems ?? []).map { ($0.name, $0.value ?? "") },
        uniquingKeysWith: { first, _ in first }
      )
      seen.withLock { $0 = (query, callbackScheme) }

      let claims: [String: Any] = ["sub": UUID().uuidString, "email": email,
                                   "name": "Web Sign-In", "iss": "", "aud": "", "exp": 0, "iat": 0]
      let idToken = String(decoding: try JSONSerialization.data(withJSONObject: claims), as: UTF8.self)
      var response = URLComponents()
      response.scheme = components.scheme
      response.host = components.host
      response.port = components.port
      response.path = components.path
      response.queryItems = [URLQueryItem(name: "providerId", value: query["providerId"]),
                             URLQueryItem(name: "id_token", value: idToken)]
      let link = try #require(response.url).absoluteString
      let result = [URLQueryItem(name: "authType", value: query["authType"]),
                    URLQueryItem(name: "link", value: link),
                    URLQueryItem(name: "eventId", value: query["eventId"])]

      var callback = URLComponents()
      callback.scheme = callbackScheme
      if query["apn"] != nil {
        callback.host = "firebase.auth"
        callback.path = "/"
        callback.queryItems = result
      } else {
        var inner = URLComponents()
        inner.scheme = components.scheme
        inner.host = components.host
        inner.port = components.port
        inner.path = "/__/auth/callback"
        inner.queryItems = result
        callback.host = "firebaseauth"
        callback.path = "/link"
        callback.queryItems = [URLQueryItem(name: "deep_link_id", value: try #require(inner.url).absoluteString)]
      }
      return try #require(callback.url)
    }
  }

  private func newEmail() -> String {
    "web-\(UUID().uuidString.lowercased())@example.com"
  }

  @Test func signsInThroughAURLScheme() async throws {
    let app = try EmulatorApp()
    let auth = app.auth
    auth.webAppIdentity = .urlScheme(appIdentifier: "dev.firebase-swift.tests")
    let email = newEmail()
    let page = EmulatorPage(email: email)

    let result = try await auth.signIn(with: OAuthProvider(providerID: "microsoft.com", auth: auth),
                                       presenter: page)

    #expect(result.user.email == email)
    #expect(result.user.providerData.map(\.providerID) == ["microsoft.com"])
    let seen = try #require(page.seen.withLock { $0 })
    #expect(seen.scheme == "app-1-123-ios-123ab")
    #expect(seen.query["ibi"] == "dev.firebase-swift.tests")
    #expect(seen.query["appId"] == "1:123:ios:123ab")
    #expect(seen.query["providerId"] == "microsoft.com")
    #expect(seen.query["authType"] == "signInWithRedirect")
    #expect(seen.query["apn"] == nil)
    // No scopes were asked for, so there's no empty "scopes=".
    #expect(seen.query["scopes"] == nil)
  }

  @Test func signsInThroughAnAndroidActivity() async throws {
    let app = try EmulatorApp()
    let auth = app.auth
    auth.webAppIdentity = .android(packageName: "dev.firebase_swift.tests",
                                   sha1Certificate: "AB:CD:EF:01")
    let email = newEmail()
    let page = EmulatorPage(email: email)

    let result = try await auth.signIn(with: OAuthProvider(providerID: "github.com", auth: auth),
                                       presenter: page)

    #expect(result.user.email == email)
    #expect(result.user.providerData.map(\.providerID) == ["github.com"])
    let seen = try #require(page.seen.withLock { $0 })
    #expect(seen.scheme == "genericidp")
    #expect(seen.query["apn"] == "dev.firebase_swift.tests")
    #expect(seen.query["sha1Cert"] == "abcdef01")
    #expect(seen.query["publicKey"] != nil)
    #expect(seen.query["ibi"] == nil)
  }

  /// `Auth.webPresenter` is used when none is passed, and linking works as signing in does.
  @Test func linksAnAnonymousUserWithTheAuthsPresenter() async throws {
    let app = try EmulatorApp()
    let auth = app.auth
    let anonymous = try await auth.signInAnonymously().user
    let email = newEmail()
    auth.webPresenter = EmulatorPage(email: email)

    let result = try await anonymous.link(with: OAuthProvider(providerID: "yahoo.com", auth: auth))

    #expect(result.user.uid == anonymous.uid)
    #expect(!result.user.isAnonymous)
    #expect(result.user.providerData.map(\.providerID) == ["yahoo.com"])
  }

  #if !canImport(AuthenticationServices)
    /// Off Apple platforms, Sign in with Apple goes through the page too.
    @Test func signsInWithAppleThroughThePage() async throws {
      let app = try EmulatorApp()
      let auth = app.auth
      auth.webAppIdentity = .android(packageName: "dev.firebase_swift.tests", sha1Certificate: "ab")
      let email = newEmail()
      let result = try await auth.signIn(with: OAuthProvider(providerID: "apple.com", auth: auth),
                                         presenter: EmulatorPage(email: email))
      #expect(result.user.providerData.map(\.providerID) == ["apple.com"])
    }
  #endif
}
