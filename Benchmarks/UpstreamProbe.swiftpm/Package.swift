// swift-tools-version: 6.2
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

// The background probe with firebase-ios-sdk's own Database instead of the
// port's, to measure upstream's releases on a device. It shares the probe's
// model and UI (symlinked from BackgroundProbe.swiftpm). See
// ../BackgroundProbe.swiftpm/README.md.

import AppleProductTypes
import PackageDescription

/// The release to measure: 11.8.0 (the last with the URLSession WebSocket of
/// #14188), or 13.2.0 (SocketRocket, the release the port is synced to).
/// Each version is its own app, so both can be installed side by side.
let sdkVersion = "11.8.0"

let package = Package(
    name: "UpstreamProbe",
    platforms: [.iOS("18.0")],
    products: [
        .iOSApplication(
            name: "Upstream \(sdkVersion)",
            targets: ["UpstreamProbe"],
            bundleIdentifier: "dev.firebase-swift.UpstreamProbe.v\(sdkVersion.split(separator: ".").joined(separator: "-"))",
            displayVersion: "1.0",
            bundleVersion: "1",
            accentColor: .presetColor(.blue),
            supportedDeviceFamilies: [.phone, .pad],
            supportedInterfaceOrientations: [.portrait, .landscapeLeft, .landscapeRight]
        ),
    ],
    dependencies: [
        .package(url: "https://github.com/firebase/firebase-ios-sdk.git", exact: Version(stringLiteral: sdkVersion)),
    ],
    targets: [
        .executableTarget(
            name: "UpstreamProbe",
            dependencies: [
                .product(name: "FirebaseCore", package: "firebase-ios-sdk"),
                .product(name: "FirebaseDatabase", package: "firebase-ios-sdk"),
            ],
            path: "Sources"
        ),
    ]
)
