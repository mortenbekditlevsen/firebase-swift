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
| Linux, Android | `FileKeychain` | `$XDG_DATA_HOME/firebase/keychain` (`~/.local/share` without it), in a directory only the user can open. Not encrypted |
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

### Linux desktops: libsecret

On a desktop, the Secret Service (GNOME Keyring, KWallet) keeps secrets
encrypted with the user's login password, and locks them when they log out.
libsecret is its C library. A plug:

- a system library target for `libsecret-1` (`pkgConfig: "libsecret-1"`), with
  a header that includes `<libsecret/secret.h>`;
- a `SecretSchema` with string attributes `service`, `key` and `accessGroup`
  (use "" for nil);
- `secret_password_storev_sync`, `secret_password_lookupv_sync` and
  `secret_password_clearv_sync`, the variants that take a `GHashTable` of
  attributes (the `...` variants can't be called from Swift). They store
  strings, so store the data Base64-encoded.

Servers and containers usually have no Secret Service (no D-Bus session, or no
unlocked keyring). Check once at startup and fall back to the default there:

```swift
FirebaseApp.keychain = LibsecretKeychain.isAvailable ? LibsecretKeychain() : FileKeychain()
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
