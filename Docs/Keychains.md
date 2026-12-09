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
| Android | `FileKeychain` | `$XDG_DATA_HOME/firebase/keychain` (`~/.local/share` without it), in a directory only the user can open. Not encrypted |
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
         traits: ["Firestore"])
```

### Android: the Android Keystore

The Keystore keeps keys in hardware where the device has it, and never hands
them out. Encrypt the items with a Keystore key and keep them in the default
`FileKeychain`, which takes `encrypt` and `decrypt` functions for this.

On the Kotlin side, a helper with AES-GCM and a key that's created on first
use:

```kotlin
object FirebaseKeystore {
    private const val ALIAS = "firebase-keychain"

    private fun key(): SecretKey {
        val keyStore = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (keyStore.getKey(ALIAS, null) as? SecretKey)?.let { return it }
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        generator.init(
            KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build()
        )
        return generator.generateKey()
    }

    /** The IV (12 bytes), then the ciphertext and tag. */
    @JvmStatic
    fun encrypt(plaintext: ByteArray): ByteArray {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key())
        return cipher.iv + cipher.doFinal(plaintext)
    }

    @JvmStatic
    fun decrypt(sealed: ByteArray): ByteArray {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, sealed, 0, 12))
        return cipher.doFinal(sealed, 12, sealed.size - 12)
    }
}
```

On the Swift side, call it through your app's JNI bridge (for example
swift-java's), and pass the calls to `FileKeychain`:

```swift
FirebaseApp.keychain = FileKeychain(
    encrypt: { try FirebaseKeystoreBridge.encrypt($0) },
    decrypt: { try FirebaseKeystoreBridge.decrypt($0) }
)
```

Things to get right:
- The calls come from any thread, so the bridge must attach the thread to the
  JVM (`AttachCurrentThread`) if it isn't already.
- Set `XDG_DATA_HOME` to the files directory first, as for the defaults (see
  the README's Android section).
- Exclude `files/firebase/keychain` from Auto Backup
  (`dataExtractionRules`/`fullBackupContent`). Keystore keys don't move to a
  new device, so restored items can't be decrypted there; the user just signs
  in again, but it's cleaner not to restore them.
- Jetpack Security's `EncryptedFile` and `EncryptedSharedPreferences` did the
  same, but are deprecated.

Without this, the default keeps items in the app's private files, which other
apps can't read, and which Android encrypts at rest with the device's file
encryption. The Keystore adds protection against someone who can read the
app's files, such as through a backup or a rooted device.
