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

/// Where App Check keeps its token and, with `AppAttestProvider`, the App Attest artifact: a
/// `FirebaseKeychain`, the storage Auth uses too.
///
/// By default App Check uses `FirebaseApp.keychain`: the keychain on Apple platforms
/// (`AppCheckSystemKeychain`, in upstream's format), the Secret Service on Linux and the Android
/// Keystore on Android where they're available, and a `FileKeychain` elsewhere, unless the app
/// sets its own. `AppCheck.setAppCheckProviderFactory(_:keychain:)` sets App Check's alone.
public typealias AppCheckKeychain = FirebaseKeychain
