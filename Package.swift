// swift-tools-version:6.2
import PackageDescription

// The firebase-ios-sdk release this package corresponds to. Keep in sync with
// FirebaseVersion() in Sources/FirebaseCore/App.swift; see UPSTREAM.md.
let firebaseVersion = "13.2.0"

/// Firestore and the dependencies only it needs (gRPC, abseil, nanopb), which are by far the
/// largest. Apps that don't use Firestore can disable the trait so SwiftPM doesn't fetch them:
/// `.package(url: ..., traits: [])`. Enabled by default, as in firebase-ios-sdk 13.
let firestoreTrait = Trait(
  name: "Firestore",
  description: "Enables Firestore support and its underlying dependencies (gRPC, Abseil)."
)

/// On Linux, Auth and App Check keep their secrets in the Secret Service (GNOME Keyring,
/// KWallet) where it's available, through libsecret, which is loaded at run time: nothing is
/// needed to build, and without it they use a `FileKeychain`. Apps that don't want the Secret
/// Service leave the trait out, as with Firestore:
/// `.package(url: ..., traits: ["Firestore", "AndroidKeystore"])`.
/// Enabled by default; it does nothing on other platforms.
let libsecretTrait = Trait(
  name: "Libsecret",
  description: "On Linux, keeps Auth's and App Check's secrets in the Secret Service (libsecret)."
)

/// On Android, Auth and App Check encrypt their secrets with a key in the Android Keystore,
/// through JNI, where the process has a Java VM (apps do; executables run from a shell don't):
/// without one, they use a `FileKeychain`. Leave the trait out to use the `FileKeychain` always:
/// `.package(url: ..., traits: ["Firestore", "Libsecret"])`.
/// Enabled by default; it does nothing on other platforms.
let androidKeystoreTrait = Trait(
  name: "AndroidKeystore",
  description: "On Android, encrypts Auth's and App Check's secrets with a key in the Android Keystore."
)

/// swift-nio. On Windows, 2.105.2 with Windows fixes, until a release has
/// them: casts in CNIOWindows.h, so modules with C++ interop can import NIO
/// (apple/swift-nio#3801), and would-block from the socket calls
/// (apple/swift-nio#3708, and #3800 for reads). See Docs/UpstreamPatches.md.
///
/// Elsewhere Apple's, which swift-nio-ssl and swift-nio-transport-services
/// depend on: two packages named swift-nio in one graph make SwiftPM warn of
/// conflicting identities, which it will make an error. (The manifest sees
/// the host, so a build for Windows from another host gets Apple's.)
#if os(Windows)
let swiftNIO: Package.Dependency = .package(
    url: "https://github.com/mortenbekditlevsen/swift-nio.git", branch: "windows-2.105.2"
)
#else
let swiftNIO: Package.Dependency = .package(url: "https://github.com/apple/swift-nio.git", from: "2.105.2")
#endif

let package = Package(
    name: "firebase-swift",
    platforms: [
        .iOS(.v18),
        // The OS versions that have Synchronization's Mutex.
        .tvOS(.v18),
        .macOS(.v15),
        .macCatalyst(.v18),
        .watchOS(.v11),
    ],
    products: [
        .library(name: "FirebaseCore", targets: ["FirebaseCore"]),
        .library(name: "FirebaseAppCheck", targets: ["FirebaseAppCheck"]),
        .library(name: "FirebaseAuth", targets: ["FirebaseAuth"]),
        .library(name: "FirebaseDatabase", targets: ["FirebaseDatabase"]),
        .library(name: "FirebaseFunctions", targets: ["FirebaseFunctions"]),
        .library(name: "FirebaseStorage", targets: ["FirebaseStorage"]),
        .library(name: "FirebaseFirestore", targets: ["FirebaseFirestore"]),
    ],
    traits: [
        firestoreTrait,
        libsecretTrait,
        androidKeystoreTrait,
        .default(enabledTraits: [firestoreTrait.name, libsecretTrait.name,
                                 androidKeystoreTrait.name]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-log.git", from: "1.5.0"),
        .package(url: "https://github.com/apple/swift-crypto.git", from: "3.0.0"),
        .package(
            url: "https://github.com/apple/swift-collections.git",
            from: "1.3.0",
            traits: ["UnstableSortedCollections"]
        ),
        .package(url: "https://github.com/apple/swift-atomics.git", from: "1.2.0"),
        swiftNIO,
        // 2.37.3: builds with recent Windows SDKs (10.0.26100).
        .package(url: "https://github.com/apple/swift-nio-ssl.git", from: "2.37.3"),
        .package(url: "https://github.com/apple/swift-nio-transport-services.git", from: "1.21.0"),
        .package(
            url: "https://github.com/mortenbekditlevsen/leveldb.git",
            branch: "1.22.2-windows"
        ),
        // The versions firebase-ios-sdk 13.1 pins, with Linux and Windows
        // build fixes. grpc-ios depends on abseil and BoringSSL itself; these
        // take the place of its versions. See Docs/UpstreamPatches.md.
        .package(
            url: "https://github.com/mortenbekditlevsen/abseil-cpp-SwiftPM.git",
            branch: "windows-fixes-0.20250512.1"
        ),
        .package(url: "https://github.com/mortenbekditlevsen/grpc-ios.git", branch: "windows-1.83.1"),
        .package(url: "https://github.com/mortenbekditlevsen/boringSSL-SwiftPM.git", branch: "windows-0.41.0"),
        .package(
          url: "https://github.com/firebase/nanopb.git",
          "2.30910.0" ..< "2.30911.0"
        ),
    ],
    targets: [
        .target(
            name: "FirebaseCore",
            dependencies: [
                .target(name: "CFirebaseJNI",
                        condition: .when(platforms: [.android], traits: [androidKeystoreTrait.name])),
            ],
            path: "Sources/FirebaseCore"
        ),
        // jni.h, for AndroidKeystoreKeychain.
        .target(
            name: "CFirebaseJNI",
            path: "Sources/CFirebaseJNI"
        ),
        .target(
            name: "FirebaseShared",
            path: "Sources/FirebaseShared",
            exclude: [
                "third_party/FirebaseDataEncoder/LICENSE",
                "third_party/FirebaseDataEncoder/METADATA",
            ]
        ),
        // FirebaseAppCheck, with a port of Google's AppCheckCore
        // (github.com/google/app-check) in AppCheckCore/, as upstream builds on it.
        .target(
            name: "FirebaseAppCheck",
            dependencies: [
                "FirebaseCore",
                "FirebaseShared",
                .product(name: "Logging", package: "swift-log"),
                .product(name: "Crypto", package: "swift-crypto"),
            ],
            path: "Sources/FirebaseAppCheck",
            // AppCheckCore is written for Swift 5 mode, as upstream builds it.
            swiftSettings: [.swiftLanguageMode(SwiftLanguageMode.v5)]
        ),
        .target(
            name: "FirebaseAuth",
            dependencies: [
                "FirebaseCore",
                .product(name: "Logging", package: "swift-log"),
                .product(name: "Crypto", package: "swift-crypto"),
            ],
            path: "Sources/FirebaseAuth"
        ),
        .target(
          name: "FirebaseFunctions",
          dependencies: [
            "FirebaseCore",
            "FirebaseShared",
            .product(name: "Logging", package: "swift-log"),
          ],
          path: "Sources/FirebaseFunctions"
        ),

            .target(
              name: "FirebaseStorage",
              dependencies: [
                "FirebaseCore",
                "FirebaseShared",
                .product(name: "Logging", package: "swift-log"),
              ],
              path: "Sources/FirebaseStorage",
              swiftSettings: [
                .swiftLanguageMode(SwiftLanguageMode.v6),
              ]
            ),

        // leveldb's C API on its own. The leveldb module's other headers are
        // C++, so importing it would need C++ interop in FirebaseDatabase and
        // in every app that imports FirebaseDatabase.
        .target(
            name: "CLevelDB",
            dependencies: ["leveldb"],
            path: "Sources/CLevelDB",
            exclude: ["LICENSE", "METADATA"]
        ),

        // A WebSocket client over WinHTTP (Windows' HTTP client), for
        // WinHTTPDatabaseTransport. Empty on other platforms.
        .target(
            name: "CWinHTTP",
            path: "Sources/CWinHTTP",
            linkerSettings: [.linkedLibrary("winhttp", .when(platforms: [.windows]))]
        ),

        .target(
            name: "FirebaseDatabase",
            dependencies: [
                "FirebaseCore",
                "FirebaseShared",
                "CLevelDB",
                .target(name: "CWinHTTP", condition: .when(platforms: [.windows])),
                .product(name: "Logging", package: "swift-log"),
                .product(name: "Atomics", package: "swift-atomics"),
                .product(name: "SortedCollections", package: "swift-collections"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOHTTP1", package: "swift-nio"),
                .product(name: "NIOWebSocket", package: "swift-nio"),
                // swift-nio-ssl's Swift layer doesn't support Windows; the
                // Database uses WinHTTPDatabaseTransport there.
                .product(
                    name: "NIOSSL",
                    package: "swift-nio-ssl",
                    condition: .when(platforms: [.macOS, .iOS, .tvOS, .watchOS, .visionOS, .macCatalyst, .linux, .android])
                ),
                .product(
                    name: "NIOTransportServices",
                    package: "swift-nio-transport-services",
                    condition: .when(platforms: [.macOS, .iOS, .tvOS, .watchOS, .visionOS, .macCatalyst])
                ),
                .product(
                    name: "Crypto",
                    package: "swift-crypto",
                    condition: .when(platforms: [.linux, .windows, .android])
                ),
            ],
            path: "Sources/FirebaseDatabase",
            exclude: [
              "third_party/LevelDB/LICENSE",
            ],
            swiftSettings: [
              // `~Escapable` scanners over `Span` (FJSONScanner), as swift-nio does.
              .enableExperimentalFeature("Lifetimes"),
            ],
        ),

        .target(
          name: "FirebaseFirestoreInternalWrapper",
          dependencies: [
            //"FirebaseAppCheckInterop",
            "FirebaseCore",
            "leveldb",
            .product(name: "Logging", package: "swift-log"),
            .product(name: "nanopb", package: "nanopb",
                     condition: .when(traits: [firestoreTrait.name])),
            .product(name: "abseil", package: "abseil-cpp-SwiftPM",
                     condition: .when(traits: [firestoreTrait.name])),
            .product(name: "gRPC-cpp", package: "grpc-ios",
                     condition: .when(traits: [firestoreTrait.name])),
          ],
          path: "Sources/Firestore",
          exclude: [ // ObjC removed
            "CHANGELOG.md",
            "CMakeLists.txt",
            "Example",
            "LICENSE",
            "Protos/CMakeLists.txt",
            "Protos/Podfile",
            "Protos/README.md",
            "Protos/build_protos.py",
            "Protos/cpp",
            "Protos/lib",
            "Protos/nanopb_cpp_generator.py",
            "Protos/protos",
            "README.md",
            "Source/CMakeLists.txt",
            "Source/Resources",
            "Swift",
            "core/CMakeLists.txt",
            "core/src/util/config_detected.h.in",
            "core/test",
            "fuzzing",
            "test.sh",
            "Source/API",
            "Source/Public",
            // Swift PM doesn't recognize hpp files, so we're relying on search paths
            // to find third_party/nlohmann_json/json.hpp.
            "third_party",

            // Exclude alternate implementations for other platforms
            // connectivity_monitor_noop.cc is used on every platform for now.
            "core/src/remote/connectivity_monitor_apple.mm",
            // filesystem_win.cc and filesystem_posix.cc guard themselves.
            // Use log_stdio.cc instead of log_apple.mm to avoid ObjC FirebaseCore dependency
            "core/src/util/log_apple.mm",
            // Exclude ObjC++ files that depend on ObjC FirebaseCore
            "core/src/credentials/firebase_auth_credentials_provider_apple.mm",
            "core/src/credentials/firebase_app_check_credentials_provider_apple.mm",
            "core/src/remote/firebase_metadata_provider_apple.mm",
          ],
          sources: [
            "Source",
            "Protos/nanopb",
            "core/include",
            "core/src",
          ],
          publicHeadersPath: "include",
          cSettings: [
            .headerSearchPath("../"),
            .headerSearchPath("Source/Public/FirebaseFirestore"),
            .headerSearchPath("Protos/nanopb"),
            .headerSearchPath("third_party/re2"),
            .define("PB_FIELD_32BIT", to: "1"),
            .define("PB_NO_PACKED_STRUCTS", to: "1"),
            .define("PB_ENABLE_MALLOC", to: "1"),
            .define("FIRFirestore_VERSION", to: firebaseVersion),
            // As upstream's CMake build (cmake/compiler_setup.cmake): no min and
            // max macros from windows.h, which break std::min and std::max.
            .define("WIN32_LEAN_AND_MEAN", to: "1", .when(platforms: [.windows])),
            .define("NOMINMAX", to: "1", .when(platforms: [.windows])),
          ],
          cxxSettings: [
            .headerSearchPath("../")
          ],
          linkerSettings: [
            .linkedFramework(
              "SystemConfiguration",
              .when(platforms: [.iOS, .macOS, .tvOS, .visionOS])
            ),
            .linkedFramework("UIKit", .when(platforms: [.iOS, .tvOS, .visionOS])),
            .linkedLibrary("c++", .when(platforms: [.iOS, .macOS, .tvOS, .visionOS, .macCatalyst, .watchOS])),
          ]
        ),
        .target(
          name: "FirebaseFirestore",
          dependencies: [
            "FirebaseCore",
            "FirebaseFirestoreInternalWrapper",
            "FirebaseShared",
          ],
          path: "Sources/Firestore",
          exclude: [
            "CHANGELOG.md",
            "CMakeLists.txt",
            "Example",
            "LICENSE",
            "Protos",
            "README.md",
            "Source",
            "Swift/Source/Resources",
            "core",
            "fuzzing",
            "include",
            "test.sh",
            "Swift/CHANGELOG.md",
            "Swift/Tests",
            "third_party/nlohmann_json",
          ],
          sources: [
            "Swift/Source",
          ],
          resources: [.process("Source/Resources/PrivacyInfo.xcprivacy")],
          swiftSettings: [
            .swiftLanguageMode(SwiftLanguageMode.v5),
            .interoperabilityMode(.Cxx),
            // So importers don't need the C++ wrapper (an internal import) for
            // the layout of this module's types, and so not C++ interop
            // either. PackageDescription has no setting for it; SwiftPM
            // allows unsafe flags in dependencies by branch, not by version.
            .unsafeFlags(["-enable-library-evolution"]),
          ]
        ),

        // AppCheckCore's unit tests (github.com/google/app-check), adapted where
        // marked "firebase-swift:", and FirebaseAppCheck's.
        .testTarget(
            name: "FirebaseAppCheckTests",
            dependencies: ["FirebaseAppCheck"],
            path: "Tests/FirebaseAppCheckTests",
            resources: [.process("Fixture")],
            swiftSettings: [.swiftLanguageMode(SwiftLanguageMode.v5)]
        ),
        .testTarget(
            name: "FirebaseCoreTests",
            dependencies: ["FirebaseCore"],
            path: "Tests/FirebaseCoreTests"
        ),
        .testTarget(
            name: "FirebaseAuthTests",
            dependencies: ["FirebaseAuth"],
            path: "Tests/FirebaseAuthTests"
        ),
        .testTarget(
            name: "FirebaseDatabaseTests",
            dependencies: [
                "FirebaseDatabase",
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOHTTP1", package: "swift-nio"),
                .product(name: "NIOWebSocket", package: "swift-nio"),
            ],
            path: "Tests/FirebaseDatabaseTests",
            resources: [.copy("Resources/syncPointSpec.json")]
        ),
        .testTarget(
            name: "FirebaseFirestoreTests",
            dependencies: ["FirebaseFirestore"],
            path: "Sources/Firestore/Swift/Tests",
            sources: ["API", "Codable", "Credentials", "Helpers"],
            swiftSettings: [
                .swiftLanguageMode(SwiftLanguageMode.v5),
                .interoperabilityMode(.Cxx),
            ]
        ),
        // Upstream's Firestore integration tests, against the Firestore emulator;
        // skipped without it. The pipeline tests need its Enterprise edition
        // (BACKEND_EDITION=enterprise, see Tests/Emulator/README.md).
        .testTarget(
            name: "FirebaseFirestoreIntegrationTests",
            dependencies: ["FirebaseFirestore"],
            path: "Sources/Firestore/Swift/Tests",
            sources: ["Integration", "IntegrationSupport", "Port", "TestHelper"],
            swiftSettings: [
                .swiftLanguageMode(SwiftLanguageMode.v5),
                .interoperabilityMode(.Cxx),
            ]
        ),
        // Imports FirebaseFirestore without C++ interoperability, as apps can.
        .testTarget(
            name: "FirestoreWithoutCxxInteropTests",
            dependencies: ["FirebaseFirestore"],
            path: "Tests/FirestoreWithoutCxxInteropTests"
        ),
        // Runs against the Firebase emulators; skipped unless started via
        // `firebase emulators:exec` (see Tests/Emulator/README.md).
        .testTarget(
            name: "FirebaseIntegrationTests",
            dependencies: [
                "FirebaseAppCheck",
                "FirebaseAuth",
                "FirebaseDatabase",
                "FirebaseFirestore",
                "FirebaseFunctions",
                "FirebaseStorage",
            ],
            path: "Tests/FirebaseIntegrationTests",
            swiftSettings: [
                .swiftLanguageMode(SwiftLanguageMode.v5),
                .interoperabilityMode(.Cxx),
            ]
        ),
        // Upstream's unit tests are being ported one file at a time; `Port`
        // holds tests for this port's own code.
        // Upstream's unit tests, adapted where marked "Port note".
        .testTarget(
            name: "FirebaseFunctionsTests",
            dependencies: ["FirebaseFunctions"],
            path: "Tests/FirebaseFunctionsTests",
            sources: ["Unit", "Support"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "FirebaseStorageTests",
            dependencies: ["FirebaseStorage"],
            path: "Tests/FirebaseStorageTests",
            exclude: [
                // Upstream's observer API (per-status handlers on a callback
                // queue); Port/StorageTaskTests covers the port's streams.
                "Unit/StorageObservableTaskTests.swift",
            ],
            sources: ["Unit", "Port", "Support"],
            swiftSettings: [
                .swiftLanguageMode(SwiftLanguageMode.v5),
            ]
        ),
        .testTarget(
            name: "FirebaseSharedTests",
            dependencies: [
                "FirebaseShared",
                .product(name: "NIOHTTP1", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
            ],
            path: "Tests/FirebaseSharedTests"
        ),
    ],
    swiftLanguageModes: [.v6],
    // Matches upstream firebase-ios-sdk 13.1 and its abseil/gRPC pins. Abseil
    // builds its own absl::string_view below C++17, so every C++ target must
    // agree on the standard or the link fails.
    cxxLanguageStandard: .gnucxx17
)
