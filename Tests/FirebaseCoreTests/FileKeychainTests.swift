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

@testable import FirebaseCore
import Foundation
import Testing

/// The default `FirebaseKeychain` off Apple platforms, which Auth keeps its user in.
struct FileKeychainTests {
  /// A keychain in a directory of its own, removed afterwards.
  private func withKeychain(_ body: (FileKeychain) throws -> Void) throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("FileKeychainTests-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try body(FileKeychain(directory: directory.appendingPathComponent("keychain")))
  }

  @Test func storesReplacesAndRemoves() throws {
    try withKeychain { keychain in
      #expect(try keychain.data(forKey: "user", service: "auth", accessGroup: nil) == nil)
      try keychain.setData(Data("one".utf8), forKey: "user", service: "auth", accessGroup: nil)
      #expect(try keychain.data(forKey: "user", service: "auth", accessGroup: nil) == Data("one".utf8))
      try keychain.setData(Data("two".utf8), forKey: "user", service: "auth", accessGroup: nil)
      #expect(try keychain.data(forKey: "user", service: "auth", accessGroup: nil) == Data("two".utf8))
      try keychain.removeData(forKey: "user", service: "auth", accessGroup: nil)
      #expect(try keychain.data(forKey: "user", service: "auth", accessGroup: nil) == nil)
    }
  }

  @Test func removingWhatIsNotThereIsNoError() throws {
    try withKeychain { keychain in
      try keychain.removeData(forKey: "user", service: "auth", accessGroup: nil)
    }
  }

  @Test func keepsServicesKeysAndAccessGroupsApart() throws {
    try withKeychain { keychain in
      let items: [(key: String, service: String, group: String?)] = [
        ("user", "auth", nil),
        ("user", "auth", ""),
        ("user", "auth", "group.example"),
        ("user", "app-check", nil),
        ("token", "auth", nil),
        // Unique where file names ignore case (macOS, Windows).
        ("User", "auth", nil),
        ("USER", "auth", nil),
      ]
      for (index, item) in items.enumerated() {
        try keychain.setData(Data([UInt8(index)]), forKey: item.key, service: item.service,
                             accessGroup: item.group)
      }
      for (index, item) in items.enumerated() {
        #expect(try keychain.data(forKey: item.key, service: item.service,
                                  accessGroup: item.group) == Data([UInt8(index)]))
      }
    }
  }

  @Test func keysCanBeAnyString() throws {
    try withKeychain { keychain in
      // Auth's keys are "<app name>_firebase_user", and app names can be anything.
      let keys = ["..", ".", "a/b", "../escape", "C:\\x", "%", "%%", "", "æøå 🔑", "1:123:ios:abc"]
      for key in keys {
        try keychain.setData(Data(key.utf8), forKey: key, service: "firebase_auth_1:123:ios:abc",
                             accessGroup: nil)
      }
      for key in keys {
        #expect(try keychain.data(forKey: key, service: "firebase_auth_1:123:ios:abc",
                                  accessGroup: nil) == Data(key.utf8))
      }
      // Everything stays inside the directory.
      let parent = keychain.directory.deletingLastPathComponent()
      #expect(try FileManager.default.contentsOfDirectory(atPath: parent.path) == ["keychain"])
    }
  }

  @Test func encryptsWithTheAppsFunctions() throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("FileKeychainTests-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    // A stand-in for a Keystore key: reverses the bytes, and adds a marker to check for.
    let keychain = FileKeychain(directory: directory,
                                encrypt: { Data("sealed:".utf8) + Data($0.reversed()) },
                                decrypt: { sealed in
                                  guard sealed.starts(with: Data("sealed:".utf8)) else {
                                    throw CocoaError(.fileReadCorruptFile)
                                  }
                                  return Data(sealed.dropFirst(7).reversed())
                                })
    try keychain.setData(Data("token".utf8), forKey: "user", service: "auth", accessGroup: nil)
    let file = keychain.itemURL(key: "user", service: "auth", accessGroup: nil)
    #expect(try Data(contentsOf: file) == Data("sealed:nekot".utf8))
    #expect(try keychain.data(forKey: "user", service: "auth", accessGroup: nil) == Data("token".utf8))
  }

  @Test func fileNamesAreEscaped() {
    #expect(FileKeychain.fileName("abc-1_2.x") == "abc-1_2.x")
    #expect(FileKeychain.fileName("A/b") == "%41%2Fb")
    #expect(FileKeychain.fileName("..") == "%2E.")
    #expect(FileKeychain.fileName("") == "%%")
    #expect(FileKeychain.fileName("ø") == "%C3%B8")
  }

  #if !os(Windows)
    @Test func onlyTheUserCanOpenTheDirectory() throws {
      try withKeychain { keychain in
        try keychain.setData(Data("secret".utf8), forKey: "user", service: "auth", accessGroup: nil)
        let attributes = try FileManager.default.attributesOfItem(atPath: keychain.directory.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o700)
      }
    }
  #endif

  #if os(Windows)
    @Test func filesAreEncryptedForTheUser() throws {
      try withKeychain { keychain in
        let secret = Data("refresh-token-secret".utf8)
        try keychain.setData(secret, forKey: "user", service: "auth", accessGroup: nil)
        let file = keychain.itemURL(key: "user", service: "auth", accessGroup: nil)
        let stored = try Data(contentsOf: file)
        #expect(stored != secret)
        #expect(stored.range(of: secret) == nil)
        #expect(try keychain.data(forKey: "user", service: "auth", accessGroup: nil) == secret)
      }
    }
  #endif
}
