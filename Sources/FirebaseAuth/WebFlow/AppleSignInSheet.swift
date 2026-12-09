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

#if canImport(AuthenticationServices) && (os(iOS) || os(macOS) || os(tvOS) || os(visionOS))
  import AuthenticationServices
  import Crypto
  import Foundation

  /// Sign in with Apple on Apple platforms: the native sheet (`ASAuthorizationController`), as
  /// Apple asks apps to use, rather than the web page. The app needs the Sign in with Apple
  /// capability.
  @MainActor
  final class AppleSignInSheet: NSObject, ASAuthorizationControllerDelegate,
    ASAuthorizationControllerPresentationContextProviding {
    private var continuation: CheckedContinuation<ASAuthorization, Error>?

    /// Shows the sheet, and returns a credential for Firebase: the ID token, the nonce it was
    /// issued for, and the name, which Apple gives the app only the first time.
    ///
    /// `scopes` are the web flow's: "email" and "name".
    static func credential(scopes: [String]) async throws -> OAuthCredential {
      let rawNonce = AuthWebUtils.randomString(withLength: 32)
      let request = ASAuthorizationAppleIDProvider().createRequest()
      request.requestedScopes = scopes.compactMap { scope in
        switch scope {
        case "email": .email
        case "name": .fullName
        default: nil
        }
      }
      request.nonce = SHA256.hash(data: Data(rawNonce.utf8))
        .map { String(format: "%02x", $0) }.joined()

      let authorization = try await AppleSignInSheet().perform(request)
      guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
            let token = credential.identityToken,
            let idToken = String(data: token, encoding: .utf8)
      else {
        throw AuthErrorUtils.webSignInUserInteractionFailure(
          reason: "Sign in with Apple returned no identity token"
        )
      }
      return OAuthProvider.appleCredential(withIDToken: idToken, rawNonce: rawNonce,
                                           fullName: credential.fullName)
    }

    private func perform(_ request: ASAuthorizationAppleIDRequest) async throws -> ASAuthorization {
      try await withCheckedThrowingContinuation { continuation in
        self.continuation = continuation
        let controller = ASAuthorizationController(authorizationRequests: [request])
        controller.delegate = self
        controller.presentationContextProvider = self
        controller.performRequests()
      }
    }

    nonisolated func authorizationController(controller: ASAuthorizationController,
                                             didCompleteWithAuthorization authorization: ASAuthorization) {
      MainActor.assumeIsolated { finish(.success(authorization)) }
    }

    nonisolated func authorizationController(controller: ASAuthorizationController,
                                             didCompleteWithError error: Error) {
      MainActor.assumeIsolated {
        if (error as? ASAuthorizationError)?.code == .canceled {
          finish(.failure(AuthErrorUtils.webContextCancelledError(message: nil)))
        } else {
          finish(.failure(error))
        }
      }
    }

    nonisolated func presentationAnchor(for controller: ASAuthorizationController)
      -> ASPresentationAnchor {
      MainActor.assumeIsolated { PresentationAnchor.keyWindow() }
    }

    private func finish(_ result: Result<ASAuthorization, Error>) {
      continuation?.resume(with: result)
      continuation = nil
    }
  }
#endif
