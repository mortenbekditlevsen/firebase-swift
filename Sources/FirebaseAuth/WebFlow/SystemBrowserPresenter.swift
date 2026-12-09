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
import Synchronization
#if os(Windows)
  import WinSDK
#endif

/// Opens Firebase's sign-in page outside the app, in the default browser by default, and waits
/// for the app to be opened with the callback URL, which it passes to `Auth.canHandle(_:)`.
///
/// The default `AuthWebPresenter` on Windows and Linux. The app registers the callback URL scheme
/// with the OS (`app-<Firebase app ID, ":" replaced by "-">`): on Windows under
/// `HKEY_CURRENT_USER\Software\Classes`, on Linux in a `.desktop` file with
/// `MimeType=x-scheme-handler/<scheme>`. The OS then starts the app with the URL, or hands it to
/// the running one, as the app arranges; the app passes it to `Auth.canHandle(_:)`.
///
/// On Android, pass `open` to open the URL in a Custom Tab, and pass the `genericidp` activity's
/// intent to `Auth.canHandle(_:)` as described in `AuthWebPresenter`.
///
/// The browser doesn't say when the user closes it: cancel the task that's signing in to stop
/// waiting.
public struct SystemBrowserPresenter: AuthWebPresenter {
  private let open: @Sendable (URL) async throws -> Void

  /// Opens the page with `open`.
  public init(open: @escaping @Sendable (URL) async throws -> Void) {
    self.open = open
  }

  #if os(Windows) || os(Linux) || os(macOS)
    /// Opens the page in the default browser.
    public init() {
      self.init(open: Self.openInDefaultBrowser)
    }
  #endif

  public func present(_ url: URL, callbackScheme: String) async throws -> URL {
    let waiter = PendingWebCallbacks.Waiter(scheme: callbackScheme)
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        guard PendingWebCallbacks.shared.add(waiter, continuation) else {
          continuation.resume(throwing: AuthErrorUtils.webContextAlreadyPresentedError(
            message: "Another sign-in page is waiting for the app to be opened"
          ))
          return
        }
        // Cancelled before it was added, when onCancel found nothing to finish.
        if Task.isCancelled {
          PendingWebCallbacks.shared.finish(
            waiter, with: .failure(AuthErrorUtils.webContextCancelledError(message: nil))
          )
          return
        }
        Task {
          do {
            try await open(url)
          } catch {
            PendingWebCallbacks.shared.finish(waiter, with: .failure(error))
          }
        }
      }
    } onCancel: {
      PendingWebCallbacks.shared.finish(
        waiter, with: .failure(AuthErrorUtils.webContextCancelledError(message: nil))
      )
    }
  }

  #if os(Windows) || os(Linux) || os(macOS)
    @Sendable static func openInDefaultBrowser(_ url: URL) async throws {
      #if os(Windows)
        let result = url.absoluteString.withCString(encodedAs: UTF16.self) { address in
          "open".withCString(encodedAs: UTF16.self) { verb in
            ShellExecuteW(nil, verb, address, nil, nil, SW_SHOWNORMAL)
          }
        }
        // ShellExecute returns a value above 32 when it succeeds.
        guard Int(bitPattern: result) > 32 else {
          throw AuthErrorUtils.webSignInUserInteractionFailure(
            reason: "Opening the browser failed (\(Int(bitPattern: result)))"
          )
        }
      #else
        let process = Process()
        #if os(macOS)
          process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
          process.arguments = [url.absoluteString]
        #else
          process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
          process.arguments = ["xdg-open", url.absoluteString]
        #endif
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
          throw AuthErrorUtils.webSignInUserInteractionFailure(
            reason: "Opening the browser failed (exit status \(process.terminationStatus))"
          )
        }
      #endif
    }
  #endif
}

/// Sign-ins waiting for the app to be opened with their callback URL: one per callback scheme.
final class PendingWebCallbacks: Sendable {
  static let shared = PendingWebCallbacks()

  final class Waiter: Sendable {
    let scheme: String
    init(scheme: String) { self.scheme = scheme.lowercased() }
  }

  private let waiting = Mutex<[(Waiter, CheckedContinuation<URL, Error>)]>([])

  /// False if a sign-in with the same scheme is waiting already.
  func add(_ waiter: Waiter, _ continuation: CheckedContinuation<URL, Error>) -> Bool {
    waiting.withLock { waiting in
      guard !waiting.contains(where: { $0.0.scheme == waiter.scheme }) else { return false }
      waiting.append((waiter, continuation))
      return true
    }
  }

  /// Resumes the sign-in waiting for the URL's scheme, if there is one.
  func handle(_ url: URL) -> Bool {
    guard let scheme = url.scheme?.lowercased() else { return false }
    let continuation = waiting.withLock { waiting -> CheckedContinuation<URL, Error>? in
      guard let index = waiting.firstIndex(where: { $0.0.scheme == scheme }) else { return nil }
      return waiting.remove(at: index).1
    }
    continuation?.resume(returning: url)
    return continuation != nil
  }

  func finish(_ waiter: Waiter, with result: Result<URL, Error>) {
    let continuation = waiting.withLock { waiting -> CheckedContinuation<URL, Error>? in
      guard let index = waiting.firstIndex(where: { $0.0 === waiter }) else { return nil }
      return waiting.remove(at: index).1
    }
    continuation?.resume(with: result)
  }
}
