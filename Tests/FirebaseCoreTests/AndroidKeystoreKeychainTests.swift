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

#if os(Android) && AndroidKeystore
  @testable import FirebaseCore
  import Foundation
  import Testing

  /// The tests run from a shell, in a process without a Java VM, where the Keystore can't be
  /// used: the SDKs fall back to a `FileKeychain`. With a VM, the Keystore is checked on an
  /// emulator by scripts/android-keystore-check.sh.
  struct AndroidKeystoreKeychainTests {
    @Test func unavailableWithoutAJavaVM() {
      #expect(AndroidKeystoreKeychain.javaVM == nil)
      #expect(!AndroidKeystoreKeychain.isAvailable)
      #expect(AndroidKeystoreKeychain() == nil)
      #expect(FirebaseApp.platformKeychain is FileKeychain)
    }

    @Test func keepsItsItemsApartFromTheFileKeychain() {
      #expect(AndroidKeystoreKeychain.defaultDirectory != FileKeychain.defaultDirectory)
      #expect(AndroidKeystoreKeychain.defaultDirectory.deletingLastPathComponent()
        == FileKeychain.defaultDirectory.deletingLastPathComponent())
    }
  }
#endif
