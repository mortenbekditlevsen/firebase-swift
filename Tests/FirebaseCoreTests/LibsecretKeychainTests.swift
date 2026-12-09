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

#if os(Linux) && Libsecret
  @testable import FirebaseCore
  import Foundation
  import Testing

  /// The Secret Service, where Linux keeps Auth's and App Check's secrets when it's available.
  /// CI runs these in a D-Bus session with an unlocked GNOME Keyring
  /// (`scripts/with-secret-service.sh`); elsewhere they're skipped, and only the fallback runs.
  struct LibsecretKeychainTests {
    /// Each test's items in a service of their own.
    private let service = "com.google.firebase.tests.\(UUID().uuidString)"

    @Test(.enabled(if: LibsecretKeychain.isAvailable, "no Secret Service"))
    func storesReplacesAndRemoves() throws {
      let keychain = try #require(LibsecretKeychain())
      #expect(try keychain.data(forKey: "user", service: service, accessGroup: nil) == nil)
      let secret = Data((0 ... 255).map { UInt8($0) })
      try keychain.setData(secret, forKey: "user", service: service, accessGroup: nil)
      #expect(try keychain.data(forKey: "user", service: service, accessGroup: nil) == secret)
      try keychain.setData(Data("two".utf8), forKey: "user", service: service, accessGroup: nil)
      #expect(try keychain.data(forKey: "user", service: service, accessGroup: nil) == Data("two".utf8))
      try keychain.removeData(forKey: "user", service: service, accessGroup: nil)
      #expect(try keychain.data(forKey: "user", service: service, accessGroup: nil) == nil)
      // Removing what isn't there isn't an error.
      try keychain.removeData(forKey: "user", service: service, accessGroup: nil)
    }

    @Test(.enabled(if: LibsecretKeychain.isAvailable, "no Secret Service"))
    func keepsKeysAndAccessGroupsApart() throws {
      let keychain = try #require(LibsecretKeychain())
      let items: [(key: String, group: String?)] = [("a", nil), ("a", "group"), ("b", nil)]
      for (index, item) in items.enumerated() {
        try keychain.setData(Data([UInt8(index)]), forKey: item.key, service: service,
                             accessGroup: item.group)
      }
      for (index, item) in items.enumerated() {
        #expect(try keychain.data(forKey: item.key, service: service,
                                  accessGroup: item.group) == Data([UInt8(index)]))
        try keychain.removeData(forKey: item.key, service: service, accessGroup: item.group)
      }
    }

    @Test(.enabled(if: LibsecretKeychain.isAvailable, "no Secret Service"))
    func isTheDefault() {
      #expect(FirebaseApp.platformKeychain is LibsecretKeychain)
    }

    @Test(.enabled(if: !LibsecretKeychain.isAvailable))
    func withoutASecretServiceTheDefaultIsAFileKeychain() {
      #expect(LibsecretKeychain() == nil)
      #expect(FirebaseApp.platformKeychain is FileKeychain)
    }
  }
#endif
