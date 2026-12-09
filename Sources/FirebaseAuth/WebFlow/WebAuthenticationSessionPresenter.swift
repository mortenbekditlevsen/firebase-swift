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

#if canImport(AuthenticationServices) && (os(iOS) || os(macOS) || os(visionOS))
  import AuthenticationServices
  import Foundation

  /// Shows Firebase's sign-in page in the system's sign-in sheet (`ASWebAuthenticationSession`):
  /// the default `AuthWebPresenter` on iOS, macOS and Mac Catalyst. The sheet catches the
  /// callback itself, so the app doesn't register the URL scheme.
  public struct WebAuthenticationSessionPresenter: AuthWebPresenter {
    /// Whether the sheet doesn't share cookies with Safari, so the user signs in to the provider
    /// again, and the system doesn't ask whether the app may use the website.
    public var prefersEphemeralWebBrowserSession: Bool
    private let anchor: (@MainActor @Sendable () -> ASPresentationAnchor)?

    /// A sheet over `anchor`'s window: by default the key window.
    public init(prefersEphemeralWebBrowserSession: Bool = false,
                anchor: (@MainActor @Sendable () -> ASPresentationAnchor)? = nil) {
      self.prefersEphemeralWebBrowserSession = prefersEphemeralWebBrowserSession
      self.anchor = anchor
    }

    public func present(_ url: URL, callbackScheme: String) async throws -> URL {
      let session = await WebAuthenticationSession(anchor: anchor ?? { PresentationAnchor.keyWindow() })
      return try await session.run(url, callbackScheme: callbackScheme,
                                   ephemeral: prefersEphemeralWebBrowserSession)
    }
  }

  /// One `ASWebAuthenticationSession`, and the window it's shown over.
  @MainActor
  private final class WebAuthenticationSession: NSObject,
    ASWebAuthenticationPresentationContextProviding {
    private let anchor: @MainActor @Sendable () -> ASPresentationAnchor
    private var session: ASWebAuthenticationSession?

    init(anchor: @escaping @MainActor @Sendable () -> ASPresentationAnchor) {
      self.anchor = anchor
    }

    func run(_ url: URL, callbackScheme: String, ephemeral: Bool) async throws -> URL {
      try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
          let session = ASWebAuthenticationSession(url: url, callbackURLScheme: callbackScheme) {
            callbackURL, error in
            if let callbackURL {
              continuation.resume(returning: callbackURL)
            } else if let error = error as? ASWebAuthenticationSessionError,
                      error.code == .canceledLogin {
              continuation.resume(throwing: AuthErrorUtils.webContextCancelledError(message: nil))
            } else {
              continuation.resume(throwing: error ?? AuthErrorUtils.webSignInUserInteractionFailure(
                reason: "The sign-in sheet ended without a result"
              ))
            }
          }
          session.presentationContextProvider = self
          session.prefersEphemeralWebBrowserSession = ephemeral
          self.session = session
          // When it can't start, the completion handler isn't called.
          if !session.start() {
            continuation.resume(throwing: AuthErrorUtils.webContextAlreadyPresentedError(
              message: "The sign-in sheet couldn't be shown"
            ))
          }
        }
      } onCancel: {
        Task { @MainActor in self.session?.cancel() }
      }
    }

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession)
      -> ASPresentationAnchor {
      MainActor.assumeIsolated { anchor() }
    }
  }
#endif

#if canImport(AuthenticationServices) && (os(iOS) || os(macOS) || os(tvOS) || os(visionOS))
  import AuthenticationServices
  #if canImport(UIKit)
    import UIKit
  #elseif canImport(AppKit)
    import AppKit
  #endif

  /// The window sign-in sheets are shown over.
  enum PresentationAnchor {
    /// The key window, else any of the app's windows.
    @MainActor static func keyWindow() -> ASPresentationAnchor {
      #if canImport(UIKit)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let windows = scenes.flatMap(\.windows)
        if let window = windows.first(where: \.isKeyWindow) ?? windows.first {
          return window
        }
        if let scene = scenes.first {
          return UIWindow(windowScene: scene)
        }
        return ASPresentationAnchor()
      #else
        return NSApplication.shared.keyWindow ?? NSApplication.shared.windows.first
          ?? ASPresentationAnchor()
      #endif
    }
  }
#endif
