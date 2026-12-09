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

import FirebaseCore
import Foundation

/// Auth's storage in a `FirebaseKeychain`: the app's (`FirebaseApp.keychain`), or a
/// `FileKeychain` where there's no system keychain.
///
/// Data Auth stored before, in the keychain in upstream's format or in UserDefaults on Linux and
/// Android, is moved over the first time it's read, so a signed-in user stays signed in when an
/// app sets a keychain of its own, or updates from a release that used UserDefaults.
final class AuthFirebaseKeychain: AuthStorage {
  private let service: String
  private let keychain: any FirebaseKeychain
  /// Where Auth kept its data before.
  private let previous: (any AuthStorage)?

  static func storage(identifier: String) -> Self {
    Self(service: identifier)
  }

  convenience init(service: String) {
    self.init(service: service, keychain: FirebaseApp.keychain ?? FileKeychain(),
              previous: Self.previousStorage(service: service))
  }

  init(service: String, keychain: any FirebaseKeychain, previous: (any AuthStorage)?) {
    self.service = service
    self.keychain = keychain
    self.previous = previous
  }

  func data(forKey key: String) throws -> Data? {
    if let data = try keychain.data(forKey: key, service: service, accessGroup: nil) {
      return data
    }
    guard let previous, let data = try? previous.data(forKey: key) else {
      return nil
    }
    try keychain.setData(data, forKey: key, service: service, accessGroup: nil)
    try? previous.removeData(forKey: key)
    return data
  }

  func setData(_ data: Data, forKey key: String) throws {
    try keychain.setData(data, forKey: key, service: service, accessGroup: nil)
    // So that removing it later can't bring back older data.
    try? previous?.removeData(forKey: key)
  }

  func removeData(forKey key: String) throws {
    try keychain.removeData(forKey: key, service: service, accessGroup: nil)
    try? previous?.removeData(forKey: key)
  }

  /// Where Auth stored its data when the app had no keychain of its own: the keychain on Apple
  /// platforms (UserDefaults for processes that can't use it), UserDefaults elsewhere.
  static func previousStorage(service: String) -> (any AuthStorage)? {
    #if canImport(Security)
      if AuthKeychainServices.isAvailable {
        return AuthKeychainServices(service: service)
      }
    #endif
    return AuthUserDefaults(service: service)
  }
}
