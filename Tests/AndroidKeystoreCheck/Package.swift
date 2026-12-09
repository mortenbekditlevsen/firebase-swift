// swift-tools-version:6.2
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

// AndroidKeystoreKeychain with a real Android Keystore: a library that a Java program, run on a
// device or emulator by app_process, loads and calls with its Java VM. The unit tests can't do
// this, as they run without one. See scripts/android-keystore-check.sh.

import PackageDescription

let package = Package(
    name: "AndroidKeystoreCheck",
    dependencies: [
        // Without Firestore, which this doesn't need.
        .package(name: "firebase-swift", path: "../..", traits: ["AndroidKeystore"]),
    ],
    targets: [
        // The JNI entry point, which hands the Java VM to the checks.
        .target(name: "CKeystoreCheck"),
        .target(
            name: "KeystoreCheck",
            dependencies: [
                "CKeystoreCheck",
                .product(name: "FirebaseCore", package: "firebase-swift"),
            ]
        ),
    ]
)

// A shared library, loaded by Java's System.load.
package.products = [.library(name: "KeystoreCheck", type: .dynamic, targets: ["KeystoreCheck"])]
