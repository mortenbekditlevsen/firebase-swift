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

/// Secure storage for what the SDKs keep between launches: Auth's signed-in user (with its
/// refresh token), App Check's token and App Attest's artifact. All of them are secrets.
///
/// Upstream keeps them in the keychain. On Apple platforms this port does too, in upstream's
/// format, so a switch from the Firebase iOS SDK keeps the user signed in. Elsewhere the default
/// is the Secret Service on Linux where it's available (`LibsecretKeychain`), the Android Keystore
/// on Android where it's available (`AndroidKeystoreKeychain`), and a `FileKeychain` otherwise.
/// To keep them somewhere else, set `FirebaseApp.keychain` before using Auth or App Check.
///
/// Items are identified by `service` and `key`, and by `accessGroup` when it isn't nil (the
/// `FirebaseOptions.appGroupID`, for sharing between an app and its extensions).
///
/// The methods are synchronous, as the keychain's, libsecret's and DPAPI's are: they're called
/// when Auth starts and when its user changes, so they should be quick.
public protocol FirebaseKeychain: Sendable {
  /// Returns the stored data, or nil if there's none.
  func data(forKey key: String, service: String, accessGroup: String?) throws -> Data?

  /// Stores data, replacing any stored before.
  func setData(_ data: Data, forKey key: String, service: String, accessGroup: String?) throws

  /// Removes stored data. Removing data that isn't there isn't an error.
  func removeData(forKey key: String, service: String, accessGroup: String?) throws
}

public extension FirebaseApp {
  /// Where Auth and App Check keep their secrets, for every app. Nil, the default, means the
  /// keychain on Apple platforms, in upstream's format, the Secret Service on Linux and the
  /// Android Keystore on Android where they're available, and a `FileKeychain` elsewhere.
  ///
  /// Set it before the first `Auth.auth()` and before App Check is created (when the app is
  /// configured), as both read it when they're created. Data Auth stored before (in the
  /// keychain, or in UserDefaults on Linux and Android) is moved over the first time it's read,
  /// so a signed-in user stays signed in. `AppCheck.setAppCheckProviderFactory(_:keychain:)`
  /// sets App Check's storage alone.
  static var keychain: (any FirebaseKeychain)? {
    get { _keychain.withLock { $0 } }
    set { _keychain.withLock { $0 = newValue } }
  }

  private static let _keychain = Mutex<(any FirebaseKeychain)?>(nil)

  /// The SDKs' keychain where there's no system keychain and the app set none: on Linux the
  /// Secret Service if it's available (with the `Libsecret` trait), on Android the Keystore if
  /// it's available (with the `AndroidKeystore` trait), else a `FileKeychain`.
  package static var platformKeychain: any FirebaseKeychain {
    #if os(Linux) && Libsecret
      if let keychain = LibsecretKeychain() {
        return keychain
      }
    #endif
    #if os(Android) && AndroidKeystore
      if let keychain = AndroidKeystoreKeychain() {
        return keychain
      }
    #endif
    return FileKeychain()
  }
}

/// Keeps each item in a file of its own: the default `FirebaseKeychain` where there's no system
/// keychain.
///
/// - Linux and Android: in `$XDG_DATA_HOME/firebase/keychain` (`~/.local/share` without it),
///   in a directory only the user can open. On Android, set `XDG_DATA_HOME` to the app's files
///   directory, which other apps can't read (see the README). The files aren't encrypted, so
///   anyone who can read the user's files can read them. The defaults are libsecret on a
///   desktop and the Android Keystore on Android where they're available.
/// - Windows: in `%LOCALAPPDATA%\Firebase\Keychain`, encrypted for the user with DPAPI
///   (`CryptProtectData`), as browsers keep their secrets.
/// - Apple platforms: in Application Support. The SDKs don't use it there unless the app sets
///   it; the keychain is better.
///
/// To encrypt the files another way, pass `encrypt` and `decrypt`.
public struct FileKeychain: FirebaseKeychain {
  /// The directory the items are kept in.
  public let directory: URL
  private let encrypt: @Sendable (Data) throws -> Data
  private let decrypt: @Sendable (Data) throws -> Data

  /// Items in `directory`, which is created when the first is stored. On Windows they're
  /// encrypted with DPAPI.
  public init(directory: URL) {
    self.init(directory: directory, encrypt: Self.protect, decrypt: Self.unprotect)
  }

  /// Items in the platform's directory, as described above.
  public init() {
    self.init(directory: Self.defaultDirectory)
  }

  /// Items in `directory` (by default the platform's), encrypted by `encrypt` before they're
  /// written and decrypted by `decrypt` after they're read, instead of with DPAPI on Windows.
  public init(directory: URL? = nil,
              encrypt: @escaping @Sendable (Data) throws -> Data,
              decrypt: @escaping @Sendable (Data) throws -> Data) {
    self.directory = directory ?? Self.defaultDirectory
    self.encrypt = encrypt
    self.decrypt = decrypt
  }

  public func data(forKey key: String, service: String, accessGroup: String?) throws -> Data? {
    let url = itemURL(key: key, service: service, accessGroup: accessGroup)
    guard FileManager.default.fileExists(atPath: url.path) else { return nil }
    return try decrypt(Data(contentsOf: url))
  }

  public func setData(_ data: Data, forKey key: String, service: String,
                      accessGroup: String?) throws {
    let url = itemURL(key: key, service: service, accessGroup: accessGroup)
    try createDirectory(url.deletingLastPathComponent())
    // Written next to the item, then moved over it: a reader sees the old data or the new.
    try encrypt(data).write(to: url, options: .atomic)
  }

  public func removeData(forKey key: String, service: String, accessGroup: String?) throws {
    let url = itemURL(key: key, service: service, accessGroup: accessGroup)
    guard FileManager.default.fileExists(atPath: url.path) else { return }
    try FileManager.default.removeItem(at: url)
  }

  // MARK: Files

  /// `<directory>/<service>/<access group>/<key>`, each part escaped.
  func itemURL(key: String, service: String, accessGroup: String?) -> URL {
    directory
      .appendingPathComponent(Self.fileName(service), isDirectory: true)
      // "%" alone can't be an escaped name, so it can stand for no access group.
      .appendingPathComponent(accessGroup.map(Self.fileName) ?? "%", isDirectory: true)
      .appendingPathComponent(Self.fileName(key), isDirectory: false)
  }

  /// A name that's valid on every file system and unique even where names ignore case:
  /// lowercase letters, digits, "-", "_" and "." stay, everything else becomes `%XX`. A leading
  /// "." is escaped too, so a name is never "." or "..".
  static func fileName(_ string: String) -> String {
    var name = ""
    for (index, byte) in string.utf8.enumerated() {
      switch byte {
      case UInt8(ascii: "a") ... UInt8(ascii: "z"), UInt8(ascii: "0") ... UInt8(ascii: "9"),
           UInt8(ascii: "-"), UInt8(ascii: "_"):
        name.append(Character(Unicode.Scalar(byte)))
      case UInt8(ascii: ".") where index > 0:
        name.append(".")
      default:
        name += "%" + String(byte, radix: 16, uppercase: true).leftPadded(to: 2)
      }
    }
    return name.isEmpty ? "%%" : name
  }

  /// Creates the item's directories, with the root only the user can open.
  private func createDirectory(_ url: URL) throws {
    let fileManager = FileManager.default
    guard !fileManager.fileExists(atPath: url.path) else { return }
    #if os(Windows)
      // %LOCALAPPDATA% is the user's already; the items are encrypted for the user.
      try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
    #else
      try fileManager.createDirectory(at: directory, withIntermediateDirectories: true,
                                      attributes: [.posixPermissions: 0o700])
      try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
      try fileManager.createDirectory(at: url, withIntermediateDirectories: true,
                                      attributes: [.posixPermissions: 0o700])
    #endif
  }

  static var defaultDirectory: URL {
    let environment = ProcessInfo.processInfo.environment
    #if os(Windows)
      let base = environment["LOCALAPPDATA"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        ?? FileManager.default.homeDirectoryForCurrentUser
          .appendingPathComponent("AppData/Local", isDirectory: true)
      return base.appendingPathComponent("Firebase/Keychain", isDirectory: true)
    #elseif canImport(Darwin)
      return URL.applicationSupportDirectory
        .appendingPathComponent("Firebase/Keychain", isDirectory: true)
    #else
      let dataHome = environment["XDG_DATA_HOME"] ?? NSHomeDirectory() + "/.local/share"
      return URL(fileURLWithPath: dataHome, isDirectory: true)
        .appendingPathComponent("firebase/keychain", isDirectory: true)
    #endif
  }

  // MARK: Encryption

  #if os(Windows)
    /// Encrypts for the user, with DPAPI.
    @Sendable static func protect(_ data: Data) throws -> Data {
      try DataProtection.protect(data)
    }

    @Sendable static func unprotect(_ data: Data) throws -> Data {
      try DataProtection.unprotect(data)
    }
  #else
    @Sendable static func protect(_ data: Data) throws -> Data { data }
    @Sendable static func unprotect(_ data: Data) throws -> Data { data }
  #endif
}

private extension String {
  func leftPadded(to length: Int) -> String {
    String(repeating: "0", count: max(0, length - count)) + self
  }
}

#if os(Windows)
  import WinSDK

  /// DPAPI: data only the same Windows user can decrypt.
  enum DataProtection {
    static func protect(_ data: Data) throws -> Data {
      try transform(data, name: "CryptProtectData") { input, output in
        CryptProtectData(input, nil, nil, nil, nil, DWORD(CRYPTPROTECT_UI_FORBIDDEN), output)
      }
    }

    static func unprotect(_ data: Data) throws -> Data {
      try transform(data, name: "CryptUnprotectData") { input, output in
        CryptUnprotectData(input, nil, nil, nil, nil, DWORD(CRYPTPROTECT_UI_FORBIDDEN), output)
      }
    }

    private static func transform(
      _ data: Data, name: String,
      // WinSDK imports DPAPI's BOOL results as Bool.
      _ call: (UnsafeMutablePointer<DATA_BLOB>, UnsafeMutablePointer<DATA_BLOB>) -> Bool
    ) throws -> Data {
      var bytes = [UInt8](data)
      return try bytes.withUnsafeMutableBufferPointer { buffer in
        var input = DATA_BLOB(cbData: DWORD(buffer.count), pbData: buffer.baseAddress)
        var output = DATA_BLOB()
        guard call(&input, &output) else {
          throw NSError(domain: "com.firebase.keychain", code: Int(GetLastError()),
                        userInfo: [NSLocalizedFailureReasonErrorKey: "\(name) failed"])
        }
        defer { LocalFree(output.pbData) }
        guard let result = output.pbData else { return Data() }
        return Data(bytes: result, count: Int(output.cbData))
      }
    }
  }
#endif
