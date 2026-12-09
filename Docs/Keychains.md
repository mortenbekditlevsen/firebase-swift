# Keychains

Auth keeps the signed-in user between launches, with its refresh token, which
signs in as that user until it's revoked. App Check keeps its token, and App
Attest's artifact. They're kept in a `FirebaseKeychain`:

```swift
public protocol FirebaseKeychain: Sendable {
  func data(forKey key: String, service: String, accessGroup: String?) throws -> Data?
  func setData(_ data: Data, forKey key: String, service: String, accessGroup: String?) throws
  func removeData(forKey key: String, service: String, accessGroup: String?) throws
}
```

Set your own before the first `Auth.auth()` and before configuring the app:

```swift
FirebaseApp.keychain = MyKeychain()
FirebaseApp.configure()
```

Auth moves a user it stored before (in the keychain, or in UserDefaults on
Linux and Android) into the new keychain the first time it reads it, so
switching keychains keeps users signed in. App Check's token isn't moved; App
Check gets a new one.

The methods are synchronous: Auth calls them when it starts and when the user
changes. Return nil for an item that isn't there. Throw for real failures:
if reading the user fails when Auth starts, Auth logs the error
(I-AUT000001) and starts without a user.

## The defaults

| Platform | Default | Where |
|---|---|---|
| Apple | The keychain, in upstream's format | Data protection keychain; UserDefaults (Auth) or memory (App Check) for processes that can't use it |
| Linux | `LibsecretKeychain` where the Secret Service is available, else `FileKeychain` | GNOME Keyring or KWallet; else as on Android |
| Android | `AndroidKeystoreKeychain` where the process has a Java VM, else `FileKeychain` | `$XDG_DATA_HOME/firebase/android-keystore`, encrypted with a key in the Android Keystore; else `$XDG_DATA_HOME/firebase/keychain` (`~/.local/share` without it), in a directory only the user can open, not encrypted |
| Windows | `FileKeychain` | `%LOCALAPPDATA%\Firebase\Keychain`, encrypted for the user with DPAPI |

## Recommendations

### Apple platforms

Keep the default. It's upstream's, so items survive a switch from the
official SDK, and keychain sharing with access groups works as there.

### Windows

Keep the default. DPAPI (`CryptProtectData`) encrypts with a key tied to the
user's login, as browsers do with saved passwords. Other users and other
machines can't decrypt the files, but programs running as the same user can.

The Credential Manager (`CredWriteW`) looks like a natural fit, but it stores
at most 2,560 bytes per credential, and Auth's user (with its ID token) can be
larger.

### Linux: the Secret Service (the default)

On a desktop, the Secret Service (GNOME Keyring, KWallet) keeps secrets
encrypted with the user's login password, and locks them when they log out.
With the `Libsecret` trait, on by default, the SDKs use it through libsecret
(`LibsecretKeychain`) wherever it works, and `FileKeychain` elsewhere.

- **Nothing to install to build.** libsecret is loaded at run time
  (`dlopen("libsecret-1.so.0")`), so there's no build dependency, and a
  binary built with the trait runs on machines without libsecret.
- **Checked once per process:** libsecret must load, and the Secret Service
  must store and remove an item. Servers, containers, sessions without D-Bus,
  and keyrings without a default collection fail the check and get the
  `FileKeychain`.
- **Moving between them:** a user saved in the `FileKeychain` (in a session
  without the Secret Service) is moved into the Secret Service when it's
  next available. The other way doesn't work: the Secret Service is
  unreachable then, so the user is signed out in that session.
- **Items** are passwords with the attributes `service`, `key` and
  `accessGroup` in the schema `com.google.firebase.Keychain`, labelled
  "Firebase <service> <key>", so they're recognizable in Seahorse.

To turn it off, for example on servers where D-Bus calls aren't wanted,
leave the trait out. Listing traits replaces the defaults, so list the
others you use:

```swift
.package(url: "https://github.com/mortenbekditlevsen/firebase-swift.git", branch: "main",
         traits: ["Firestore", "AndroidKeystore"])
```

### Android: the Android Keystore (the default)

The Keystore keeps keys in secure hardware where the device has it, and
never hands them out. With the `AndroidKeystore` trait, on by default, the
SDKs encrypt their items with a Keystore key (`AndroidKeystoreKeychain`) and
keep them in the app's files.

- **Nothing to set up on Android 12 (API 31) and later.** The Keystore is
  used through JNI, from Swift, and the process's Java VM is found with
  `JNI_GetCreatedJavaVMs`. Before Android 12 it can't be found, so set it
  before using Auth or App Check, from `JNI_OnLoad` or your JNI bridge:

  ```swift
  @_cdecl("JNI_OnLoad")
  func JNI_OnLoad(_ vm: UnsafeMutableRawPointer, _ reserved: UnsafeMutableRawPointer?) -> Int32 {
      AndroidKeystoreKeychain.javaVM = vm
      return 0x0001_0006 // JNI_VERSION_1_6
  }
  ```

- **Checked once per VM:** a key must encrypt and decrypt. Processes without
  a Java VM, such as executables run from a shell (the unit tests), get the
  `FileKeychain`.
- **The key** is a 256-bit AES key with the alias
  `com.google.firebase.keychain`, created on first use. Items are encrypted
  with AES-GCM, with the item's service, key and access group authenticated
  too, so a file copied over another item's doesn't decrypt.
- **Where:** `$XDG_DATA_HOME/firebase/android-keystore` (set `XDG_DATA_HOME`
  to the files directory, as for the defaults: see the README's Android
  section), apart from the `FileKeychain`'s `firebase/keychain`. A user Auth
  stored there (without the Keystore, or before this release) is moved over
  and encrypted the first time it's read.
- **Backups:** Keystore keys don't move to a new device, so restored items
  can't be decrypted there. They read as missing and are removed, and the
  user signs in again. To skip restoring them, exclude
  `files/firebase/android-keystore` from Auto Backup
  (`dataExtractionRules`/`fullBackupContent`).
- **Tested** by `scripts/android-keystore-check.sh`, which runs
  `AndroidKeystoreKeychain` with the Keystore in an emulator's Java VM
  (`app_process`), on Android 9 and 14 in CI.

To turn it off and keep the items in the `FileKeychain`, leave the trait
out, as for libsecret above:

```swift
.package(url: "https://github.com/mortenbekditlevsen/firebase-swift.git", branch: "main",
         traits: ["Firestore", "Libsecret"])
```

Without the Keystore, the `FileKeychain` keeps the items in the app's
private files, which other apps can't read, and which Android encrypts at
rest with the device's file encryption. The Keystore adds protection against
someone who can read the app's files, such as through a backup or a rooted
device.
