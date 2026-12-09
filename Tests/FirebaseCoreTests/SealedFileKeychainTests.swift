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
import Synchronization
import Testing

/// The file format of `AndroidKeystoreKeychain`, with a stand-in for the Keystore's cipher.
/// The Keystore itself is checked on an emulator (scripts/android-keystore-check.sh).
struct SealedFileKeychainTests {
  /// Reverses the bytes and appends the context; "loses its key" when told to.
  final class FakeSealer: KeychainSealer {
    struct Failure: Error {}
    private let state = Mutex((keyLost: false, failing: false))

    func loseKey() { state.withLock { $0.keyLost = true } }
    func fail() { state.withLock { $0.failing = true } }

    func seal(_ data: Data, context: Data) throws -> Data {
      Data(data.reversed()) + context
    }

    func open(_ sealed: Data, context: Data) throws -> Data? {
      let (keyLost, failing) = state.withLock { ($0.keyLost, $0.failing) }
      if failing { throw Failure() }
      guard !keyLost, sealed.count >= context.count, sealed.suffix(context.count) == context
      else { return nil }
      return Data(sealed.dropLast(context.count).reversed())
    }
  }

  private func withKeychain(_ body: (SealedFileKeychain, FakeSealer) throws -> Void) throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("SealedFileKeychainTests-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let sealer = FakeSealer()
    try body(SealedFileKeychain(directory: directory, sealer: sealer), sealer)
  }

  private func file(_ keychain: SealedFileKeychain, _ key: String,
                    accessGroup: String? = nil) throws -> Data? {
    try keychain.files.data(forKey: key, service: "auth", accessGroup: accessGroup)
  }

  @Test func storesSealedReplacesAndRemoves() throws {
    try withKeychain { keychain, _ in
      #expect(try keychain.data(forKey: "user", service: "auth", accessGroup: nil) == nil)
      try keychain.setData(Data("one".utf8), forKey: "user", service: "auth", accessGroup: nil)
      #expect(try keychain.data(forKey: "user", service: "auth", accessGroup: nil) == Data("one".utf8))

      let stored = try #require(try file(keychain, "user"))
      #expect(stored.starts(with: SealedFileKeychain.magic))
      #expect(stored.range(of: Data("one".utf8)) == nil)

      try keychain.setData(Data("two".utf8), forKey: "user", service: "auth", accessGroup: nil)
      #expect(try keychain.data(forKey: "user", service: "auth", accessGroup: nil) == Data("two".utf8))
      try keychain.removeData(forKey: "user", service: "auth", accessGroup: nil)
      #expect(try keychain.data(forKey: "user", service: "auth", accessGroup: nil) == nil)
      try keychain.removeData(forKey: "user", service: "auth", accessGroup: nil)
    }
  }

  @Test func storesEmptyData() throws {
    try withKeychain { keychain, _ in
      try keychain.setData(Data(), forKey: "user", service: "auth", accessGroup: nil)
      #expect(try keychain.data(forKey: "user", service: "auth", accessGroup: nil) == Data())
    }
  }

  /// The context is the item's escaped path, so names that differ only in ways the escaping
  /// keeps apart get different ones.
  @Test func contextsAreUniquePerItem() {
    let contexts = [
      SealedFileKeychain.context(key: "user", service: "auth", accessGroup: nil),
      SealedFileKeychain.context(key: "user", service: "auth", accessGroup: "%"),
      SealedFileKeychain.context(key: "user", service: "auth", accessGroup: ""),
      SealedFileKeychain.context(key: "auth/user", service: "", accessGroup: nil),
      SealedFileKeychain.context(key: "User", service: "auth", accessGroup: nil),
    ]
    #expect(Set(contexts).count == contexts.count)
  }

  /// A file copied over another item's is the other item's, sealed for it: it doesn't open,
  /// and the item reads as missing.
  @Test func itemCopiedOverAnotherIsRemoved() throws {
    try withKeychain { keychain, _ in
      try keychain.setData(Data("alice".utf8), forKey: "alice", service: "auth", accessGroup: nil)
      let alice = try #require(try file(keychain, "alice"))
      try keychain.files.setData(alice, forKey: "bob", service: "auth", accessGroup: nil)

      #expect(try keychain.data(forKey: "bob", service: "auth", accessGroup: nil) == nil)
      #expect(try file(keychain, "bob") == nil)
      #expect(try keychain.data(forKey: "alice", service: "auth", accessGroup: nil) == Data("alice".utf8))
    }
  }

  /// After the key is lost (a restore on another device), items read as missing and are
  /// removed, so the next sign-in stores the user again.
  @Test func itemsWhoseKeyIsLostAreRemoved() throws {
    try withKeychain { keychain, sealer in
      try keychain.setData(Data("one".utf8), forKey: "user", service: "auth", accessGroup: "group")
      sealer.loseKey()
      #expect(try keychain.data(forKey: "user", service: "auth", accessGroup: "group") == nil)
      #expect(try file(keychain, "user", accessGroup: "group") == nil)
    }
  }

  /// A file in another format (not written by this keychain) isn't handed out as an item.
  @Test func fileWithoutTheFormatIsRemoved() throws {
    try withKeychain { keychain, _ in
      try keychain.files.setData(Data("plain".utf8), forKey: "user", service: "auth", accessGroup: nil)
      #expect(try keychain.data(forKey: "user", service: "auth", accessGroup: nil) == nil)
      #expect(try file(keychain, "user") == nil)
    }
  }

  /// Other failures (the Keystore unreachable for a moment) are errors, and keep the item.
  @Test func failuresThrowAndKeepTheItem() throws {
    try withKeychain { keychain, sealer in
      try keychain.setData(Data("one".utf8), forKey: "user", service: "auth", accessGroup: nil)
      sealer.fail()
      #expect(throws: FakeSealer.Failure.self) {
        try keychain.data(forKey: "user", service: "auth", accessGroup: nil)
      }
      #expect(try file(keychain, "user") != nil)
    }
  }
}
