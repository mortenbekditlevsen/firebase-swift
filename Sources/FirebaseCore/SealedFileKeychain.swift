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

/// Authenticated encryption with a key the keychain never sees, such as one in the Android
/// Keystore.
protocol KeychainSealer: Sendable {
  /// Encrypts `data`, authenticating `context` with it.
  func seal(_ data: Data, context: Data) throws -> Data

  /// Decrypts what `seal` returned for the same `context`. Nil if it can't be: the key is gone
  /// (a backup restored on another device, the Keystore reset) or the data doesn't authenticate
  /// (sealed with another key, for another item, or altered). Throws for other failures.
  func open(_ sealed: Data, context: Data) throws -> Data?
}

/// Items in files, as `FileKeychain` keeps them, sealed by a `KeychainSealer`. Each item's
/// name is authenticated with it, so a file copied over another item's doesn't decrypt.
///
/// A file is a format byte string (`magic`), then what the sealer returned. An item that can't
/// be decrypted is removed and reads as nil: its key is gone for good, and Auth then starts
/// without a user, as it would without the item.
struct SealedFileKeychain: FirebaseKeychain {
  /// "\0FKS" and the format's version, 1.
  static let magic = Data([0x00, 0x46, 0x4B, 0x53, 0x01])

  let files: FileKeychain
  let sealer: any KeychainSealer

  init(directory: URL, sealer: any KeychainSealer) {
    files = FileKeychain(directory: directory, encrypt: { $0 }, decrypt: { $0 })
    self.sealer = sealer
  }

  func data(forKey key: String, service: String, accessGroup: String?) throws -> Data? {
    guard let file = try files.data(forKey: key, service: service, accessGroup: accessGroup)
    else { return nil }
    let context = Self.context(key: key, service: service, accessGroup: accessGroup)
    if file.starts(with: Self.magic),
       let data = try sealer.open(file.dropFirst(Self.magic.count), context: context) {
      return data
    }
    try files.removeData(forKey: key, service: service, accessGroup: accessGroup)
    return nil
  }

  func setData(_ data: Data, forKey key: String, service: String,
               accessGroup: String?) throws {
    let context = Self.context(key: key, service: service, accessGroup: accessGroup)
    try files.setData(Self.magic + sealer.seal(data, context: context), forKey: key,
                      service: service, accessGroup: accessGroup)
  }

  func removeData(forKey key: String, service: String, accessGroup: String?) throws {
    try files.removeData(forKey: key, service: service, accessGroup: accessGroup)
  }

  /// The item's path below the directory: its parts escaped, so it's unique for each item.
  static func context(key: String, service: String, accessGroup: String?) -> Data {
    let parts = [FileKeychain.fileName(service), accessGroup.map(FileKeychain.fileName) ?? "%",
                 FileKeychain.fileName(key)]
    return Data(parts.joined(separator: "/").utf8)
  }
}
