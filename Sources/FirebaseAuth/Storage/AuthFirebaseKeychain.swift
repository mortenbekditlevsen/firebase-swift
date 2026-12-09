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

/// Auth's storage in a `FirebaseKeychain`: the app's (`FirebaseApp.keychain`), or
/// `FirebaseApp.platformKeychain` where there's no system keychain.
///
/// Data Auth stored before is moved over the first time it's read, so a signed-in user stays
/// signed in when an app sets a keychain of its own, when the Secret Service becomes available
/// on Linux, or after an update from a release that used UserDefaults.
final class AuthFirebaseKeychain: AuthStorage {
  private let service: String
  private let keychain: any FirebaseKeychain
  /// Where Auth may have kept its data before, the most recent first.
  private let previous: [any AuthStorage]

  static func storage(identifier: String) -> Self {
    Self(service: identifier)
  }

  convenience init(service: String) {
    let keychain = FirebaseApp.keychain ?? FirebaseApp.platformKeychain
    self.init(service: service, keychain: keychain,
              previous: Self.previousStorages(service: service, keychain: keychain))
  }

  init(service: String, keychain: any FirebaseKeychain, previous: [any AuthStorage]) {
    self.service = service
    self.keychain = keychain
    self.previous = previous
  }

  func data(forKey key: String) throws -> Data? {
    if let data = try keychain.data(forKey: key, service: service, accessGroup: nil) {
      return data
    }
    for storage in previous {
      guard let data = try? storage.data(forKey: key) else { continue }
      try keychain.setData(data, forKey: key, service: service, accessGroup: nil)
      for storage in previous {
        try? storage.removeData(forKey: key)
      }
      return data
    }
    return nil
  }

  func setData(_ data: Data, forKey key: String) throws {
    try keychain.setData(data, forKey: key, service: service, accessGroup: nil)
    // So that removing it later can't bring back older data.
    for storage in previous {
      try? storage.removeData(forKey: key)
    }
  }

  func removeData(forKey key: String) throws {
    try keychain.removeData(forKey: key, service: service, accessGroup: nil)
    for storage in previous {
      try? storage.removeData(forKey: key)
    }
  }

  /// Where Auth may have stored its data when not in `keychain`: on Apple platforms the
  /// keychain (UserDefaults for processes that can't use it); elsewhere a `FileKeychain` (when
  /// the Secret Service wasn't available, or before an app set its own keychain) and UserDefaults
  /// (before this release).
  static func previousStorages(service: String,
                               keychain: any FirebaseKeychain) -> [any AuthStorage] {
    #if canImport(Security)
      if AuthKeychainServices.isAvailable {
        return [AuthKeychainServices(service: service)]
      }
      return [AuthUserDefaults(service: service)]
    #else
      var storages: [any AuthStorage] = []
      if !(keychain is FileKeychain) {
        storages.append(AuthFirebaseKeychain(service: service, keychain: FileKeychain(),
                                             previous: []))
      }
      storages.append(AuthUserDefaults(service: service))
      return storages
    #endif
  }
}
