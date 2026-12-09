# firebase-swift

[![CI](https://github.com/mortenbekditlevsen/firebase-swift/actions/workflows/ci.yml/badge.svg?branch=main&event=push)](https://github.com/mortenbekditlevsen/firebase-swift/actions/workflows/ci.yml)
[![Pinboard](https://github.com/mortenbekditlevsen/firebase-swift/actions/workflows/pinboard.yml/badge.svg?branch=main&event=push)](https://github.com/mortenbekditlevsen/firebase-swift/actions/workflows/pinboard.yml)
[![Swift 6.2 | 6.3 | 6.4](https://img.shields.io/badge/Swift-6.2%20%7C%206.3%20%7C%206.4-F05138?logo=swift&logoColor=white)](#platforms)
[![Platforms: iOS | macOS | tvOS | watchOS | Mac Catalyst | Linux | Android | Windows](https://img.shields.io/badge/Platforms-iOS%20%7C%20macOS%20%7C%20tvOS%20%7C%20watchOS%20%7C%20Mac%20Catalyst%20%7C%20Linux%20%7C%20Android%20%7C%20Windows-blue)](#platforms)

A Swift port of the [Firebase Apple SDK](https://github.com/firebase/firebase-ios-sdk)
(release 13.2.0) that runs on Apple platforms, Linux, Android and Windows. There is no
Objective-C: Auth, Database, Functions, Storage and App Check are written in
Swift, and Firestore wraps upstream's C++ core through Swift's C++
interoperability.

It **replaces** the official SDK, so an app can't use both in the same target.
Nothing has been released yet, and the API can still change.

## Modules

| Product | What's there |
|---|---|
| `FirebaseAppCheck` | `AppCheck` with the debug provider everywhere, and DeviceCheck and App Attest on Apple platforms; tokens for the other SDKs ([setup](#app-check)) |
| `FirebaseCore` | `FirebaseApp` (default and named apps, `delete()`), `FirebaseOptions` from `GoogleService-Info.plist`, `google-services.json` or a web app's config |
| `FirebaseAuth` | Email and password, email links, anonymous, custom tokens, and credentials from Google, Apple, Facebook, GitHub, Twitter, Game Center and other OAuth providers. Also multi-factor auth (phone and TOTP), user management, and listeners. Phone auth and web-based sign-in (`OAuthProvider`) need iOS. |
| `FirebaseDatabase` | Realtime Database: reads, writes, listeners, queries, transactions, `onDisconnect`, offline persistence |
| `FirebaseFirestore` | Upstream's C++ core with the Swift API: documents, queries, listeners, batches, transactions, aggregations, bundles, cache settings, `Codable`, vector and BSON values, pipelines (including realtime pipelines and window functions) ([status](Docs/FirestoreStatus.md)). |
| `FirebaseFunctions` | Callable functions, including `Codable` and streaming calls |
| `FirebaseStorage` | Uploads, downloads, listing, metadata |

Analytics, Messaging, Remote Config and the other SDKs aren't ported.

## Platforms

| Platform | Minimum | Checked in CI |
|---|---|---|
| macOS | 15 | build, unit and emulator tests |
| iOS | 18 | build, Simulator tests (phone auth, multi-factor, keychain) |
| tvOS, Mac Catalyst, watchOS | 18, 18, 11 | build |
| Linux | Swift 6.2 | build, unit and emulator tests, with Swift 6.2 and 6.4 |
| Android | Swift 6.3 SDK for Android, API 28 | build, unit tests on an emulator |
| Windows | Swift 6.3, Visual Studio 2022 | build, unit and emulator tests, with Swift 6.3 and 6.4 ([notes](#windows)) |

The Apple minimums are the first releases with
the Synchronization module's `Mutex`, which the SDKs use for their state.

## Installation

```swift
// Package.swift
dependencies: [
  .package(url: "https://github.com/mortenbekditlevsen/firebase-swift.git", branch: "main"),
],
targets: [
  .target(name: "MyApp", dependencies: [
    .product(name: "FirebaseAuth", package: "firebase-swift"),
    .product(name: "FirebaseFirestore", package: "firebase-swift"),
  ]),
]
```

No module needs Swift's C++ interoperability in its importers. Firestore uses
it inside, and keeps its C++ wrapper out of its interface.

Firestore brings gRPC, Abseil and nanopb, by far the largest dependencies. If
you don't use it, turn off the package's `Firestore` trait and SwiftPM won't
fetch them:

```swift
.package(url: "https://github.com/mortenbekditlevsen/firebase-swift.git", branch: "main",
         traits: []),
```

## Getting started

Configure the default app once, when your program starts:

```swift
import FirebaseCore

FirebaseApp.configure()
```

`configure()` looks for the app's options in this order:

1. The `FIREBASE_OPTIONS` environment variable: either the options as JSON, or
   the path of a file.
2. `GoogleService-Info.plist` in the main bundle, as upstream does.

You can also read a file yourself, or fill in `FirebaseOptions` in code:

```swift
let options = FirebaseOptions(contentsOfFile: "/etc/my-service/firebase.json")!
FirebaseApp.configure(options: options)
```

The options can come from any of the files the Firebase console gives you:

- `GoogleService-Info.plist` from an Apple app.
- `google-services.json` from an Android app.
- The `firebaseConfig` object from a web app, saved as JSON.

The console has no Linux platform, so register a Linux program as a web app.

The API is the upstream SDK's Swift API, with `async` methods only:

```swift
import FirebaseAuth
import FirebaseFirestore

let user = try await Auth.auth().signIn(withEmail: email, password: password).user
let cities = try await Firestore.firestore().collection("cities")
  .whereField("country", isEqualTo: "DK")
  .getDocuments()
```

## App Check

Set a provider factory before configuring the app, as upstream requires. The
other SDKs then send App Check tokens with their requests.

```swift
import FirebaseAppCheck

AppCheck.setAppCheckProviderFactory(AppAttestProviderFactory())
FirebaseApp.configure()
```

App Check keeps its token (and App Attest's key artifact) between launches,
where Auth keeps its user: see [Keeping secrets](#keeping-secrets). On Apple
platforms processes that can't use the data protection keychain, such as
unsigned command line tools on macOS, keep the token in memory instead
(upstream fails to get tokens there). To keep App Check's somewhere of its
own, pass `setAppCheckProviderFactory(_:keychain:)` a `FirebaseKeychain`.

Upstream also sets a default factory when the module loads; here App Check
is off until you call `setAppCheckProviderFactory`.

## Keeping secrets

Auth keeps the signed-in user (with its refresh token) between launches, and
App Check its token. On Apple platforms they're in the keychain, in
upstream's format, so a switch from the official SDK keeps the user signed
in. On Linux they're in the Secret Service (GNOME Keyring, KWallet) where
it's available, through libsecret, which is loaded at run time, so nothing is
needed to build (the `Libsecret` trait, on by default). On Android they're
encrypted with a key in the Android Keystore, through JNI, in
`$XDG_DATA_HOME/firebase/android-keystore` (the `AndroidKeystore` trait, on by
default; before Android 12, set `AndroidKeystoreKeychain.javaVM`). Elsewhere
they're in a `FileKeychain`: a file per item, in
`$XDG_DATA_HOME/firebase/keychain` on Linux and Android (in a directory only
the user can open, not encrypted), and in `%LOCALAPPDATA%\Firebase\Keychain` on
Windows, encrypted for the user with DPAPI.

To keep them somewhere else, set `FirebaseApp.keychain` to a
`FirebaseKeychain` (three methods that get, set and remove `Data` by key,
service and access group) before the first `Auth.auth()` and before
configuring the app:

```swift
FirebaseApp.keychain = MyKeychain()
FirebaseApp.configure()
```

What Auth stored before, in the keychain or (on Linux and Android, before this
release) in UserDefaults, is moved over when it's first read, so users stay
signed in. [Docs/Keychains.md](Docs/Keychains.md) has the details, and how to
turn the Secret Service and the Android Keystore off.

## Realtime Database

Reading is iterating: `values()` gives the data now and after each change,
`childEvents()` the changes to the children, and `firstValue()` the current
data (from the cache if there is some). Listening starts when the iteration
does and stops when it ends, so a task's lifetime is the listener's:

```swift
let ref = Database.database().reference().child("rooms/lobby")

for try await snapshot in ref.child("topic").values() {
  print(snapshot.value as? String ?? "")
}

for try await event in ref.child("messages").queryLimitedToLast(50).childEvents([.added, .removed]) {
  print(event.kind, event.snapshot.key ?? "")
}
```

A sequence throws if the client loses permission to read. For a UI that only
needs the latest data, `values(bufferingPolicy: .bufferingNewest(1))` skips the
ones it doesn't get to.

Each write has two forms. The plain one applies the write locally (its events
are raised at once) and queues it for the server; the `…AndWait` form also
returns once the server acknowledged it, and throws if it was rejected, so it
waits while offline. Either way, calls take effect in the order they're made.

```swift
ref.child("topic").setValue("Swift")                    // fire and forget
try await ref.child("topic").setValueAndWait("Swift")   // until the server has it
ref.child("presence/me").onDisconnect.setValue(false)

let (committed, snapshot) = try await ref.child("likes").runTransaction { data in
  data.value = ((data.value as? Int) ?? 0) + 1
  return .success(withValue: data)
}
```

### Codable

The `as:` forms decode the data as a `Decodable` type, and `setValue(from:)`
encodes an `Encodable` one, with `Database.Decoder` and `Database.Encoder`
and their strategies. They work on the database's own data, without making
the Foundation values `snapshot.value` has, and the sequences decode neither
on the database's actor nor on yours:

```swift
struct Message: Codable, Sendable {
  var text: String
  var sender: String
}

let messages = ref.child("messages")
for try await event in messages.queryLimitedToLast(50).childEvents(as: Message.self, [.added]) {
  print(event.key, event.value.text)
}
try messages.childByAutoId().setValue(from: Message(text: "Hi", sender: "me"))

let likes = try await ref.child("likes").runTransaction(as: Int.self) { likes in
  likes = (likes ?? 0) + 1
}
```

`Database.Encoder` and `Database.Decoder` are upstream's `FirebaseDataEncoder`
and `FirebaseDataDecoder`, and here they only supply the settings. Decoding
`snapshot.value` with one yourself goes through Foundation values again.

A sequence throws if the data doesn't decode; a typed transaction is aborted,
and rethrows, if its closure throws. Data the database can't store, such as
keys with `.#$[]/` or NaN, makes `setValue(from:)` throw (upstream stops the
program). Unlike upstream, data whose keys are small integers ("0", "1", …)
decodes as a dictionary or struct too, not only as an array.

### Migrating from the upstream API

There are no callbacks or observer handles:

| Upstream | Here |
|---|---|
| `observe(.value) { … }`, `removeObserver(withHandle:)` | `for try await snapshot in ref.values() { … }`; end the loop or cancel its task |
| `observe(.childAdded/.childChanged/.childRemoved/.childMoved)` | `childEvents(_:)` with `ChildEvent { kind, snapshot, previousSiblingKey }` |
| `withCancel:` | the sequence throws |
| `observeSingleEvent(of: .value)` | `firstValue()` (`getData()` asks the server first) |
| `removeAllObservers()` | end the iterations |
| `setValue(_:)`, `updateChildValues(_:)`, `removeValue()`, `setPriority(_:)` | unchanged: queued, without waiting |
| `try await setValue(_:)` and the other completion-block forms | `try await setValueAndWait(_:)`, `updateChildValuesAndWait(_:)`, `removeValueAndWait()`, `setPriorityAndWait(_:)` |
| `onDisconnectSetValue(_:)`, `onDisconnectUpdateChildValues(_:)`, `onDisconnectRemoveValue()`, `cancelDisconnectOperations()` | `onDisconnect.setValue(_:)`, `.updateChildValues(_:)`, `.removeValue()`, `.cancel()`, each also as `…AndWait` |
| `runTransactionBlock(_:)`, `runTransactionBlock(_:andCompletionBlock:withLocalEvents:)` | `try await runTransaction(applyLocally:_:)` → `(committed, snapshot)` |
| `setValue(from:)` async | `setValueAndWait(from:)` |
| `observe(.value)` + `snapshot.data(as:)` | `values(as:)`, `childEvents(as:)` |
| `runTransactionBlock` on a Codable value | `runTransaction(as:)` with `inout T?` |

> **Watch out:** `try await ref.setValue(x)` still compiles, as a call to the
> plain form, with only "no async operations occur within 'await'" and "no
> calls to throwing functions occur within 'try'" warnings. It no longer
> waits for the server or throws. Use `setValueAndWait(x)`.

### Connections

Realtime Database talks to its server over a WebSocket, opened by a
`DatabaseTransport`. There are three:

- `NIODatabaseTransport`: SwiftNIO on POSIX sockets, with swift-nio-ssl. The
  default on macOS, Linux and Android.
- `NIOTSDatabaseTransport` (Apple platforms): SwiftNIO on Network.framework,
  with the system's TLS. When the system finds a better network path (Wi-Fi
  after cellular), it reconnects on it. The default on iOS, tvOS and
  visionOS, where it coped best with network changes on a device
  ([Docs/DatabasePerformance.md](Docs/DatabasePerformance.md#on-a-device)).
- `URLSessionDatabaseTransport` (Apple platforms and Windows): the default on
  watchOS.
- `WinHTTPDatabaseTransport` (Windows): WinHTTP, Windows' own HTTP client,
  with its TLS and the system's proxy settings. The default on Windows.

Whichever it is, the client reconnects with a backoff when a connection
fails, at once when the network changes or the app returns to the
foreground, and checks a connection that may have died meanwhile. When the
network goes away, or the interface it used (Wi-Fi being turned off), the
connection is replaced without waiting for the check. Set
another transport before using the database:

```swift
let database = Database.database()
database.transport = URLSessionDatabaseTransport()
```

To bring your own WebSocket client, conform to `DatabaseTransport`: connect
in `withConnection(to:isolation:_:)`, hand the body a connection with the
server's text messages (`inbound`) and a `send` method, and close it when the
body returns. Connecting must throw on failure, `inbound` must end when the
connection does, and cancellation must close the connection.

## Differences from the upstream SDK

- **Async only.** Methods that take a completion handler upstream are
  `async` here (for Realtime Database, see [its section](#realtime-database)). There's no Combine support and no Objective-C API.
- **Concurrency.** The public types are `Sendable`; see
  [Docs/Concurrency.md](Docs/Concurrency.md) (Auth) and
  [Docs/DatabaseConcurrency.md](Docs/DatabaseConcurrency.md) (Realtime Database).
- **Performance.** Realtime Database loads, decodes and reads its cache several
  times faster than upstream, with about the same memory; see
  [Docs/DatabasePerformance.md](Docs/DatabasePerformance.md).
- **Value types.** Some upstream classes are value types here, among them
  `FirebaseOptions`, Database's `MutableData` and Firestore's `GeoPoint`. A
  copy, such as `FirebaseApp.options`, can't change the original.
- **No swizzling.** On iOS, phone auth needs the app to hand Auth its APNs
  token (`setAPNSToken(_:type:)`), remote notifications
  (`canHandleNotification(_:)`) and opened URLs (`canHandle(_:)`).
- **Auth is created on first use.** Upstream creates Auth when the app is
  configured; here the first `Auth.auth()` does. The other SDKs pick up its
  user whenever that happens, so the order doesn't matter.
- **OAuth sign-in on every platform.** `OAuthProvider` (Microsoft, GitHub,
  Yahoo…) signs in through a pluggable `AuthWebPresenter`: the system's sign-in
  sheet on Apple platforms, the default browser on Windows and Linux, and your
  Custom Tab on Android. Sign in with Apple uses the native sheet on Apple
  platforms. See [Docs/WebSignIn.md](Docs/WebSignIn.md).
- **Not ported:** the data collection flag and heartbeats.

## Android

Build with the [Swift SDK for Android](https://www.swift.org/documentation/articles/swift-sdk-for-android-getting-started.html)
(`swift build --swift-sdk aarch64-unknown-linux-android28`). Native code can't
look up an app's storage directories, so set these before using Firebase:

- `XDG_DATA_HOME` to the app's files directory (`Context.getFilesDir()`). Auth
  keeps the signed-in user there and App Check its token (see
  [Keeping secrets](#keeping-secrets)), and Firestore and Realtime Database
  their caches.
- `TMPDIR` to the app's cache directory (`Context.getCacheDir()`).
- Before Android 12 (API 31), `AndroidKeystoreKeychain.javaVM` to the
  process's `JavaVM *` (from `JNI_OnLoad` or your JNI bridge), so that Auth and
  App Check can encrypt with the Android Keystore. Later versions find it.

`google-services.json` is compiled into Android resources and can't be read as
a file at run time. Pass its contents in `FIREBASE_OPTIONS`, or copy it to the
files directory and use `FirebaseOptions(contentsOfFile:)`.

## Windows

Build with Swift 6.3 or 6.4 and the C++ library of Visual Studio 2022 (MSVC
14.4x). Later Visual Studio releases' C++ library requires a newer Clang than
Swift 6.3 and 6.4 have, and Swift 6.2's Clang is too old for Visual Studio
2022's. With Swift 6.4, pass `--build-system native` to `swift build`, `swift
test` and `swift run`: 6.4's default build system fails on Windows for packages
with resources (abseil's and this package's privacy manifests).

gRPC and Abseil have paths longer than Windows' default limit, so turn on
long paths for Git before SwiftPM fetches them:

```sh
git config --global core.longpaths true
```

- **Realtime Database** connects with `WinHTTPDatabaseTransport`. swift-nio-ssl
  doesn't build on Windows, so `NIODatabaseTransport` isn't available.
  `URLSessionDatabaseTransport` works, but swift-corelibs-foundation's
  WebSocket client splits messages over 16 KB
  ([#5671](https://github.com/swiftlang/swift-corelibs-foundation/issues/5671))
  and crashes on fragmented ones
  ([#5670](https://github.com/swiftlang/swift-corelibs-foundation/issues/5670)).
- **Caches:** the Realtime Database keeps its cache in a `firebase` folder in
  the user's Documents folder. Firestore keeps its cache in the local
  application data folder (`%LOCALAPPDATA%`), as upstream's C++ core does.
- **Dependencies:** leveldb, Abseil, gRPC, gRPC's BoringSSL and SwiftNIO come
  from forks with Windows build fixes, until the fixes are released upstream
  (see [Docs/UpstreamPatches.md](Docs/UpstreamPatches.md#dependencies)).
- **Debugging:** the toolchain writes DWARF debug info, which WinDbg and the
  Visual Studio debugger can't read. `llvm-symbolizer` from the toolchain
  can; `.github/scripts/debug-crash.ps1` runs a test under `cdb` and names its
  frames that way.

CI builds the sample app on Windows and runs its check, which goes through
the app's flow without a window. The app's window hasn't been tried there.

## Sample app

[Examples/Pinboard](Examples/Pinboard) is a small desktop app, built with
[SwiftCrossUI](https://swiftcrossui.dev), that uses Auth, Firestore, Storage,
Functions and the Realtime Database together. It runs on the Firebase
emulators without a Firebase project, and comes with the rules and functions
to deploy to your own.

## Tests

- **Unit tests:** `swift test` runs them, with no network.
- **Integration tests:** they run against the Firebase Emulator Suite. See
  [Tests/Emulator/README.md](Tests/Emulator/README.md).
- **Upstream's tests:** upstream's unit and integration tests are ported where
  they apply. Changes to them are marked "Port note".

## Keeping up with upstream

- [UPSTREAM.md](UPSTREAM.md) records which upstream release each module is
  synced to, and how to bring in later upstream changes.
- [Docs/UpstreamPatches.md](Docs/UpstreamPatches.md) lists the changes made to
  the vendored Firestore core.
- [Docs/FirestoreStatus.md](Docs/FirestoreStatus.md) tracks Firestore's
  public API.

Ideas for later work, not yet decided on, are in [Docs/Ideas.md](Docs/Ideas.md).

## License

Apache 2.0, like the upstream SDK. See [LICENSE](LICENSE).
