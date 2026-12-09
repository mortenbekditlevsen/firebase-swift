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

import Dispatch
import FirebaseCore
import Foundation
import Synchronization

/// The checks' phases, which KeystoreCheck.java runs in order, deleting the Keystore's key
/// before `keyGone` and `keyCreatedConcurrently`.
@_cdecl("keystore_check_run")
public func keystoreCheckRun(_ vm: UnsafeMutableRawPointer, _ phase: UnsafePointer<CChar>,
                             _ sdk: Int32) -> UnsafeMutablePointer<CChar> {
  let check = Check()
  do {
    switch String(cString: phase) {
    case "discovery": try discovery(check, sdk: Int(sdk))
    case "store": try store(check, vm: vm)
    case "threads": try threads(check)
    case "keyGone": try keyGone(check)
    case "keyCreatedConcurrently": try keyCreatedConcurrently(check)
    case let other: check.fail("no phase \(other)")
    }
  } catch {
    check.fail("threw \(error)")
  }
  return strdup(check.failures.joined(separator: "; "))!
}

final class Check: Sendable {
  private let recorded = Mutex<[String]>([])
  var failures: [String] { recorded.withLock { $0 } }

  func fail(_ message: String) { recorded.withLock { $0.append(message) } }

  func expect(_ condition: Bool, _ message: @autoclosure () -> String) {
    if !condition { fail(message()) }
  }
}

let directory = URL(fileURLWithPath: "/data/local/tmp/keystore-check-items", isDirectory: true)
/// The keychain `store` makes, which the later phases use.
let stored = Mutex<AndroidKeystoreKeychain?>(nil)

func data(_ string: String) -> Data { Data(string.utf8) }

/// Android 12 and later find the VM by themselves; before, the app sets it.
func discovery(_ check: Check, sdk: Int) throws {
  try? FileManager.default.removeItem(at: directory)
  if sdk >= 31 {
    check.expect(AndroidKeystoreKeychain.isAvailable, "no Keystore without javaVM on API \(sdk)")
  } else if AndroidKeystoreKeychain.isAvailable {
    print("(The VM was found without javaVM on API \(sdk) too.)")
  }
}

func store(_ check: Check, vm: UnsafeMutableRawPointer) throws {
  AndroidKeystoreKeychain.javaVM = vm
  check.expect(AndroidKeystoreKeychain.javaVM == vm, "javaVM wasn't kept")
  check.expect(AndroidKeystoreKeychain.isAvailable, "no Keystore with javaVM set")
  guard let keychain = AndroidKeystoreKeychain(directory: directory) else {
    return check.fail("init returned nil")
  }
  stored.withLock { $0 = keychain }

  check.expect(try keychain.data(forKey: "user", service: "auth", accessGroup: nil) == nil,
               "an item before any was stored")
  try keychain.setData(data("one"), forKey: "user", service: "auth", accessGroup: nil)
  check.expect(try keychain.data(forKey: "user", service: "auth", accessGroup: nil) == data("one"),
               "didn't read back what it stored")
  try keychain.setData(data("two"), forKey: "user", service: "auth", accessGroup: nil)
  check.expect(try keychain.data(forKey: "user", service: "auth", accessGroup: nil) == data("two"),
               "didn't replace the item")

  // On disk: the format's first byte, and not the data.
  let secret = data("a secret refresh token")
  try keychain.setData(secret, forKey: "token", service: "auth", accessGroup: "group")
  let file = directory.appendingPathComponent("auth/group/token")
  let contents = try Data(contentsOf: file)
  check.expect(contents.first == 0, "the file isn't in the sealed format")
  check.expect(contents.range(of: secret) == nil, "the file has the data in plain text")
  check.expect(try keychain.data(forKey: "token", service: "auth", accessGroup: nil) == nil,
               "access groups weren't kept apart")
  check.expect(try keychain.data(forKey: "token", service: "auth", accessGroup: "group") == secret,
               "didn't read the item in the access group")

  // Another item's file doesn't decrypt as this one.
  try FileManager.default.copyItem(at: file, to: directory.appendingPathComponent("auth/group/copy"))
  check.expect(try keychain.data(forKey: "copy", service: "auth", accessGroup: "group") == nil,
               "a copied file decrypted as another item")

  try keychain.setData(Data(), forKey: "empty", service: "auth", accessGroup: nil)
  check.expect(try keychain.data(forKey: "empty", service: "auth", accessGroup: nil) == Data(),
               "empty data didn't round-trip")
  let large = Data((0 ..< 100_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
  try keychain.setData(large, forKey: "large", service: "auth", accessGroup: nil)
  check.expect(try keychain.data(forKey: "large", service: "auth", accessGroup: nil) == large,
               "100 kB didn't round-trip")

  try keychain.removeData(forKey: "empty", service: "auth", accessGroup: nil)
  check.expect(try keychain.data(forKey: "empty", service: "auth", accessGroup: nil) == nil,
               "didn't remove the item")
}

/// From threads the VM doesn't know, which the keychain attaches for each call.
func threads(_ check: Check) throws {
  guard let keychain = stored.withLock({ $0 }) else { return check.fail("no keychain from store") }
  DispatchQueue.concurrentPerform(iterations: 8) { index in
    do {
      check.expect(try keychain.data(forKey: "user", service: "auth", accessGroup: nil) == data("two"),
                   "thread \(index) didn't read the item")
      let key = "thread-\(index)"
      try keychain.setData(data(key), forKey: key, service: "auth", accessGroup: nil)
      check.expect(try keychain.data(forKey: key, service: "auth", accessGroup: nil) == data(key),
                   "thread \(index) didn't read back its item")
    } catch {
      check.fail("thread \(index) threw \(error)")
    }
  }
}

/// After the key is deleted (as a restore on another device has none), items read as missing
/// and their files are removed.
func keyGone(_ check: Check) throws {
  guard let keychain = stored.withLock({ $0 }) else { return check.fail("no keychain from store") }
  check.expect(try keychain.data(forKey: "user", service: "auth", accessGroup: nil) == nil,
               "an item decrypted without its key")
  check.expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("auth/%/user").path),
               "the item's file wasn't removed")
}

/// With no key, threads storing at once create one key between them, which reads all items.
func keyCreatedConcurrently(_ check: Check) throws {
  guard let keychain = stored.withLock({ $0 }) else { return check.fail("no keychain from store") }
  DispatchQueue.concurrentPerform(iterations: 8) { index in
    do {
      try keychain.setData(data("new-\(index)"), forKey: "new-\(index)", service: "auth",
                           accessGroup: nil)
    } catch {
      check.fail("thread \(index) threw \(error)")
    }
  }
  for index in 0 ..< 8 {
    check.expect(try keychain.data(forKey: "new-\(index)", service: "auth", accessGroup: nil)
      == data("new-\(index)"), "item \(index) didn't decrypt: more than one key was created")
  }
}
