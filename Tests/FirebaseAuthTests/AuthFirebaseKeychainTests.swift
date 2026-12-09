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
import FirebaseCore
import Foundation
import Synchronization
import Testing

/// Auth's user in the app's `FirebaseKeychain`, and the move from where it was stored before.
struct AuthFirebaseKeychainTests {
  @Test func storesInTheKeychainUnderTheService() throws {
    let keychain = MemoryKeychain()
    let storage = AuthFirebaseKeychain(service: "firebase_auth_1:1:ios:1", keychain: keychain,
                                       previous: [])
    try storage.setData(Data("user".utf8), forKey: "app_firebase_user")
    #expect(keychain.items == ["firebase_auth_1:1:ios:1|app_firebase_user": Data("user".utf8)])
    #expect(try storage.data(forKey: "app_firebase_user") == Data("user".utf8))
    try storage.removeData(forKey: "app_firebase_user")
    #expect(keychain.items.isEmpty)
    #expect(try storage.data(forKey: "app_firebase_user") == nil)
  }

  @Test func movesAUserStoredBefore() throws {
    let keychain = MemoryKeychain()
    let previous = MemoryAuthStorage(service: "s")
    try previous.setData(Data("signed in".utf8), forKey: "app_firebase_user")
    let storage = AuthFirebaseKeychain(service: "s", keychain: keychain, previous: [previous])

    #expect(try storage.data(forKey: "app_firebase_user") == Data("signed in".utf8))
    #expect(keychain.items == ["s|app_firebase_user": Data("signed in".utf8)])
    #expect(try previous.data(forKey: "app_firebase_user") == nil)
  }

  @Test func theKeychainWinsOverWhatWasStoredBefore() throws {
    let keychain = MemoryKeychain()
    try keychain.setData(Data("new".utf8), forKey: "k", service: "s", accessGroup: nil)
    let previous = MemoryAuthStorage(service: "s")
    try previous.setData(Data("old".utf8), forKey: "k")
    let storage = AuthFirebaseKeychain(service: "s", keychain: keychain, previous: [previous])
    #expect(try storage.data(forKey: "k") == Data("new".utf8))
  }

  @Test func signingOutCanNotBringBackAnOlderUser() throws {
    let keychain = MemoryKeychain()
    let previous = MemoryAuthStorage(service: "s")
    try previous.setData(Data("old".utf8), forKey: "k")
    let storage = AuthFirebaseKeychain(service: "s", keychain: keychain, previous: [previous])

    try storage.setData(Data("new".utf8), forKey: "k")
    try storage.removeData(forKey: "k")
    #expect(try storage.data(forKey: "k") == nil)
  }

  @Test func aFailingKeychainFails() {
    let keychain = MemoryKeychain()
    keychain.failure = CocoaError(.fileWriteNoPermission)
    let storage = AuthFirebaseKeychain(service: "s", keychain: keychain, previous: [])
    #expect(throws: CocoaError.self) { try storage.setData(Data(), forKey: "k") }
    #expect(throws: CocoaError.self) { try storage.data(forKey: "k") }
  }

  @Test func movesAUserFromUserDefaults() throws {
    // Where Auth kept the user on Linux and Android before.
    let service = "AuthFirebaseKeychainTests-\(UUID().uuidString)"
    let userDefaults = AuthUserDefaults(service: service)
    defer { userDefaults.clear() }
    try userDefaults.setData(Data("signed in".utf8), forKey: "app_firebase_user")
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(service)
    defer { try? FileManager.default.removeItem(at: directory) }
    let storage = AuthFirebaseKeychain(service: service, keychain: FileKeychain(directory: directory),
                                       previous: [userDefaults])

    #expect(try storage.data(forKey: "app_firebase_user") == Data("signed in".utf8))
    #expect(try userDefaults.data(forKey: "app_firebase_user") == nil)
    let relaunched = AuthFirebaseKeychain(service: service,
                                          keychain: FileKeychain(directory: directory), previous: [])
    #expect(try relaunched.data(forKey: "app_firebase_user") == Data("signed in".utf8))
  }

  @Test func aFileKeychainKeepsTheUserBetweenLaunches() throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("AuthFirebaseKeychainTests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    try AuthFirebaseKeychain(service: "s", keychain: FileKeychain(directory: directory),
                             previous: [])
      .setData(Data("user".utf8), forKey: "app_firebase_user")
    let relaunched = AuthFirebaseKeychain(service: "s", keychain: FileKeychain(directory: directory),
                                          previous: [])
    #expect(try relaunched.data(forKey: "app_firebase_user") == Data("user".utf8))
  }
}

/// A `FirebaseKeychain` in memory, as an app's own might be.
final class MemoryKeychain: FirebaseKeychain {
  private let state = Mutex<(items: [String: Data], failure: (any Error)?)>(([:], nil))

  var items: [String: Data] { state.withLock { $0.items } }

  var failure: (any Error)? {
    get { state.withLock { $0.failure } }
    set { state.withLock { $0.failure = newValue } }
  }

  func data(forKey key: String, service: String, accessGroup: String?) throws -> Data? {
    try state.withLock { state in
      if let failure = state.failure { throw failure }
      return state.items[Self.name(key, service, accessGroup)]
    }
  }

  func setData(_ data: Data, forKey key: String, service: String, accessGroup: String?) throws {
    try state.withLock { state in
      if let failure = state.failure { throw failure }
      state.items[Self.name(key, service, accessGroup)] = data
    }
  }

  func removeData(forKey key: String, service: String, accessGroup: String?) throws {
    try state.withLock { state in
      if let failure = state.failure { throw failure }
      state.items[Self.name(key, service, accessGroup)] = nil
    }
  }

  private static func name(_ key: String, _ service: String, _ accessGroup: String?) -> String {
    [service, accessGroup, key].compactMap { $0 }.joined(separator: "|")
  }
}

/// An `AuthStorage` in memory, standing in for the keychain or UserDefaults Auth used before.
final class MemoryAuthStorage: AuthStorage {
  private let items = Mutex<[String: Data]>([:])

  init(service: String) {}

  static func storage(identifier: String) -> Self { Self(service: identifier) }

  func data(forKey key: String) throws -> Data? { items.withLock { $0[key] } }

  func setData(_ data: Data, forKey key: String) throws { items.withLock { $0[key] = data } }

  func removeData(forKey key: String) throws { _ = items.withLock { $0.removeValue(forKey: key) } }
}
