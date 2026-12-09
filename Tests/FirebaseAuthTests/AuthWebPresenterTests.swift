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

/// The parts of signing in through Firebase's sign-in page that don't need a server: reading the
/// page's callbacks, identifying the app, and waiting for the callback when the page is outside
/// the app. WebSignInIntegrationTests signs in against the Auth emulator.
struct AuthWebPresenterTests {
  // MARK: Callbacks

  private let link = "https://example.firebaseapp.com/__/auth/handler?providerId=microsoft.com&code=x"

  private func urlSchemeCallback(_ items: [URLQueryItem], scheme: String = "app-1-2-ios-3") -> URL {
    var inner = URLComponents(string: "https://example.firebaseapp.com/__/auth/callback")!
    inner.queryItems = items
    var outer = URLComponents()
    outer.scheme = scheme
    outer.host = "firebaseauth"
    outer.path = "/link"
    outer.queryItems = [URLQueryItem(name: "deep_link_id", value: inner.url!.absoluteString)]
    return outer.url!
  }

  private func androidCallback(_ items: [URLQueryItem]) -> URL {
    var url = URLComponents(string: "genericidp://firebase.auth/")!
    url.queryItems = items
    return url.url!
  }

  private var success: [URLQueryItem] {
    [URLQueryItem(name: "authType", value: "signInWithRedirect"),
     URLQueryItem(name: "link", value: link),
     URLQueryItem(name: "eventId", value: "event")]
  }

  @Test func readsTheURLSchemeForm() throws {
    let callback = try #require(AuthWebCallback(urlSchemeCallback(success),
                                                callbackScheme: "app-1-2-ios-3"))
    #expect(try callback.response(eventID: "event", authType: "signInWithRedirect") == link)
  }

  @Test func readsTheAndroidForm() throws {
    let callback = try #require(AuthWebCallback(androidCallback(success),
                                                callbackScheme: "genericidp"))
    #expect(try callback.response(eventID: "event", authType: "signInWithRedirect") == link)
  }

  /// Schemes are case-insensitive: the OS may hand the URL over in either case.
  @Test func matchesTheSchemeInAnyCase() {
    #expect(AuthWebCallback(urlSchemeCallback(success, scheme: "com.googleusercontent.apps.X"),
                            callbackScheme: "com.googleusercontent.apps.x") != nil)
  }

  @Test func ignoresOtherURLs() {
    #expect(AuthWebCallback(urlSchemeCallback(success), callbackScheme: "app-other") == nil)
    #expect(AuthWebCallback(URL(string: "app-1-2-ios-3://firebaseauth/other")!,
                            callbackScheme: "app-1-2-ios-3") == nil)
    #expect(AuthWebCallback(URL(string: "app-1-2-ios-3://firebaseauth/link")!,
                            callbackScheme: "app-1-2-ios-3") == nil)
  }

  @Test func rejectsAnotherSignInsCallback() throws {
    let callback = try #require(AuthWebCallback(androidCallback(success), callbackScheme: "genericidp"))
    #expect(throws: (any Error).self) {
      try callback.response(eventID: "another", authType: "signInWithRedirect")
    }
    #expect(throws: (any Error).self) {
      try callback.response(eventID: "event", authType: "reauthViaRedirect")
    }
  }

  @Test func throwsThePagesError() throws {
    let error = #"{"code":"auth/invalid-oauth-client-id","message":"Bad client"}"#
    let callback = try #require(AuthWebCallback(urlSchemeCallback([
      URLQueryItem(name: "authType", value: "signInWithRedirect"),
      URLQueryItem(name: "firebaseError", value: error),
      URLQueryItem(name: "eventId", value: "event"),
    ]), callbackScheme: "app-1-2-ios-3"))
    let thrown = #expect(throws: NSError.self) {
      try callback.response(eventID: "event", authType: "signInWithRedirect")
    }
    #expect(thrown?.code == AuthErrorCode.invalidClientID.rawValue)
  }

  @Test func throwsWithNeitherResponseNorError() throws {
    let callback = try #require(AuthWebCallback(androidCallback([
      URLQueryItem(name: "authType", value: "signInWithRedirect"),
      URLQueryItem(name: "eventId", value: "event"),
    ]), callbackScheme: "genericidp"))
    #expect(throws: (any Error).self) {
      try callback.response(eventID: "event", authType: "signInWithRedirect")
    }
  }

  // MARK: Identities

  private func query(_ items: [URLQueryItem]) -> [String: String] {
    Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
  }

  @Test func identifiesByURLScheme() {
    let identity = AuthWebAppIdentity.urlScheme(appIdentifier: "com.example.app")
    #expect(query(OAuthProvider.identityQueryItems(identity, clientID: nil, appID: "1:2:ios:3"))
      == ["ibi": "com.example.app", "appId": "1:2:ios:3"])
    #expect(query(OAuthProvider.identityQueryItems(identity, clientID: "123.apps.googleusercontent.com",
                                                   appID: "1:2:ios:3"))
      == ["ibi": "com.example.app", "clientId": "123.apps.googleusercontent.com"])
    #expect(identity.callbackScheme(clientIDScheme: nil, appID: "1:2:ios:3") == "app-1-2-ios-3")
    #expect(identity.callbackScheme(clientIDScheme: "com.googleusercontent.apps.123",
                                    appID: "1:2:ios:3") == "com.googleusercontent.apps.123")
  }

  @Test func identifiesAnAndroidApp() {
    let identity = AuthWebAppIdentity.android(packageName: "com.example.app",
                                              sha1Certificate: "AB:CD:EF:12")
    let items = query(OAuthProvider.identityQueryItems(identity, clientID: "ignored", appID: "ignored"))
    #expect(items["apn"] == "com.example.app")
    #expect(items["sha1Cert"] == "abcdef12")
    #expect(items["publicKey"] != nil)
    #expect(items["ibi"] == nil && items["appId"] == nil && items["clientId"] == nil)
    #expect(identity.callbackScheme(clientIDScheme: "x", appID: "1:2:android:3") == "genericidp")
  }

  // MARK: SystemBrowserPresenter

  /// A scheme of its own, as the tests run in parallel and a scheme waits once at a time.
  private func scheme() -> String { "test-\(UUID().uuidString.lowercased())" }

  @Test func returnsTheURLTheAppIsOpenedWith() async throws {
    let scheme = scheme()
    let callback = URL(string: "\(scheme)://firebaseauth/link?deep_link_id=x")!
    let presenter = SystemBrowserPresenter { url in
      #expect(url.absoluteString == "https://example.com/page")
      // Not this one: another scheme.
      #expect(!PendingWebCallbacks.shared.handle(URL(string: "other-\(scheme)://x")!))
      #expect(PendingWebCallbacks.shared.handle(callback))
    }
    let result = try await presenter.present(URL(string: "https://example.com/page")!,
                                             callbackScheme: scheme)
    #expect(result == callback)
    // Handled once: nothing waits any more.
    #expect(!PendingWebCallbacks.shared.handle(callback))
  }

  @Test func onePageAtATimePerScheme() async throws {
    let scheme = scheme()
    let opened = AsyncStream<Void>.makeStream()
    let first = Task {
      try await SystemBrowserPresenter { _ in opened.continuation.yield() }
        .present(URL(string: "https://example.com/1")!, callbackScheme: scheme)
    }
    for await _ in opened.stream { break }

    let error = await #expect(throws: NSError.self) {
      try await SystemBrowserPresenter { _ in }
        .present(URL(string: "https://example.com/2")!, callbackScheme: scheme)
    }
    #expect(error?.code == AuthErrorCode.webContextAlreadyPresented.rawValue)

    #expect(PendingWebCallbacks.shared.handle(URL(string: "\(scheme)://done")!))
    #expect(try await first.value.absoluteString == "\(scheme)://done")
  }

  @Test func cancellingStopsWaiting() async throws {
    let scheme = scheme()
    let opened = AsyncStream<Void>.makeStream()
    let task = Task {
      try await SystemBrowserPresenter { _ in opened.continuation.yield() }
        .present(URL(string: "https://example.com")!, callbackScheme: scheme)
    }
    for await _ in opened.stream { break }
    task.cancel()

    let error = await #expect(throws: NSError.self) { try await task.value }
    #expect(error?.code == AuthErrorCode.webContextCancelled.rawValue)
    #expect(!PendingWebCallbacks.shared.handle(URL(string: "\(scheme)://late")!))
  }

  @Test func cancelledBeforeItStartsDoesntWait() async throws {
    let task = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return try await SystemBrowserPresenter { _ in }
        .present(URL(string: "https://example.com")!, callbackScheme: scheme())
    }
    let error = await #expect(throws: NSError.self) { try await task.value }
    #expect(error?.code == AuthErrorCode.webContextCancelled.rawValue)
  }

  @Test func failingToOpenThrows() async throws {
    struct NoBrowser: Error {}
    let scheme = scheme()
    await #expect(throws: NoBrowser.self) {
      try await SystemBrowserPresenter { _ in throw NoBrowser() }
        .present(URL(string: "https://example.com")!, callbackScheme: scheme)
    }
    #expect(!PendingWebCallbacks.shared.handle(URL(string: "\(scheme)://late")!))
  }
}
