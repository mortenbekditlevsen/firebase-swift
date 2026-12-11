# Signing in with Microsoft, GitHub, Yahoo and other OAuth providers

Providers without a native SDK sign in through Firebase's sign-in page at
`https://<authDomain>/__/auth/handler`. The page sends the user to the provider
and then back to the app. `OAuthProvider` builds the page's URL and checks the
URL the user comes back with. An `AuthWebPresenter` shows the page.

```swift
let provider = OAuthProvider(providerID: "microsoft.com")
provider.scopes = ["mail.read"]
let result = try await Auth.auth().signIn(with: provider)
```

`User.link(with:presenter:)` and `User.reauthenticate(with:presenter:)` work the
same way.

`<authDomain>` is the first of the project's authorized domains that ends in
`.firebaseapp.com` or `.web.app`. To use your own domain, set
`Auth.auth().customAuthDomain = "auth.example.com"`. The domain must serve
Firebase's handler and be an authorized domain in the project. Users see this
domain while signing in, and the provider redirects back to it, so the provider
must list `https://auth.example.com/__/auth/handler` as a redirect URI.

## Setting up a provider

Enable the provider in the Firebase console, under Authentication > Sign-in
method. The provider's own console needs Firebase's sign-in page as its
redirect URL, `https://<authDomain>/__/auth/handler`. The Firebase console
shows this URL when you enable the provider. For example:

- **Microsoft:** register an app in Microsoft Entra ID (Azure), add the
  handler URL as a Web redirect URI, and enter the app's client ID and a client
  secret in Firebase.
- **GitHub:** create an OAuth app with the handler URL as its authorization
  callback URL, and enter its client ID and secret in Firebase.

The setup is the same on every platform: the app never talks to the provider
directly.

## Sign in with Apple

On Apple platforms, `OAuthProvider(providerID: "apple.com")` signs in with the
system's Sign in with Apple sheet, not the page. The app needs the Sign in with
Apple capability. The `email` and `name` scopes ask for the user's email and
name.

On other platforms, Sign in with Apple goes through the page like the other
providers, using Apple's web sign-in. That needs more setup with Apple:

1. In the Apple Developer account, create a Services ID, turn on Sign in with
   Apple for it, and add the handler URL,
   `https://<authDomain>/__/auth/handler`, as a return URL. Its domain is
   the auth domain.
2. Create a key with Sign in with Apple enabled.
3. In Firebase's Apple provider settings, enter the Services ID, the team ID,
   the key's ID and the private key.

See also [What's unverified](#whats-unverified).

## Presenters

Each platform has a default presenter. You can override it with
`Auth.webPresenter` or with the `presenter:` argument.

| Platform | Default | What the app does |
| --- | --- | --- |
| iOS, macOS, Mac Catalyst, visionOS | `WebAuthenticationSessionPresenter`, the system's sign-in sheet | Nothing |
| Windows, Linux | `SystemBrowserPresenter`, the default browser | Registers the URL scheme and passes URLs to `Auth.canHandle(_:)` |
| Android | None | Opens a Custom Tab and returns the result (see [Android](#android)) |

`WebAuthenticationSessionPresenter` takes `prefersEphemeralWebBrowserSession`
and a presentation anchor. By default the anchor is the key window.

Google's own sign-in rejects embedded web views (`disallowed_useragent`). Show
the page in the system browser or in the system's sign-in sheet, never in a web
view inside the app.

## Windows and Linux

On these platforms, the page sends the user back to
`app-<Firebase app ID, with ":" replaced by "-">://firebaseauth/link?…`. For
example, the app ID `1:123:ios:abc` gives the scheme `app-1-123-ios-abc`. To
receive that URL:

1. Register the scheme with the OS so that it opens the app:
   - **Windows:** add the key `HKEY_CURRENT_USER\Software\Classes\<scheme>`.
     Give it an empty `URL Protocol` value, and set
     `shell\open\command` to `"C:\path\to\App.exe" "%1"`.
   - **Linux:** add a `.desktop` file with
     `MimeType=x-scheme-handler/<scheme>;` and `Exec=/path/to/app %u`. Then run
     `xdg-mime default <file>.desktop x-scheme-handler/<scheme>`.
2. Pass the URL to `Auth.auth().canHandle(url)` in the running app. The OS
   starts a new process with the URL as an argument, so a second instance has
   to forward the URL to the first one, for example over a named pipe or a
   Unix domain socket, and then exit.

`SystemBrowserPresenter(open:)` can show the page some other way, such as in a
specific browser. Sign-in waits until `canHandle(_:)` receives the URL or until
the task is cancelled. Cancel the task if the user gives up, because a browser
tab gives no signal when it's closed.

## Android

Opening a Custom Tab needs an `Activity`, so Swift code can't open one. The app
opens the tab and returns the result to the presenter. In this flow, Firebase
identifies the app by its package name and the SHA-1 of its signing
certificate, as listed for the Android app in the Firebase console:

```swift
let auth = Auth.auth()
auth.webAppIdentity = .android(packageName: "com.example.app",
                               sha1Certificate: "AB:CD:…")
auth.webPresenter = SystemBrowserPresenter { url in
  try await openCustomTab(url) // Calls the app's Kotlin code, e.g. over JNI.
}
```

The page opens the app through an intent for `genericidp://firebase.auth` and
puts the result in the intent's extras. Declare an activity for that intent,
and add the extras to the URL as query items:

```xml
<activity android:name=".SignInCallbackActivity" android:exported="true"
          android:launchMode="singleTask">
  <intent-filter>
    <action android:name="android.intent.action.VIEW" />
    <category android:name="android.intent.category.DEFAULT" />
    <category android:name="android.intent.category.BROWSABLE" />
    <data android:scheme="genericidp" android:host="firebase.auth" />
  </intent-filter>
</activity>
```

```kotlin
class SignInCallbackActivity : Activity() {
  override fun onCreate(savedInstanceState: Bundle?) {
    super.onCreate(savedInstanceState)
    val url = Uri.parse("genericidp://firebase.auth/").buildUpon().apply {
      for (key in listOf("authType", "eventId", "link", "firebaseError")) {
        intent.getStringExtra(key)?.let { appendQueryParameter(key, it) }
      }
    }.build()
    authCanHandle(url.toString()) // Calls Auth.canHandle(_:) in Swift.
    finish()
  }
}
```

The SHA-1 must belong to the key that signs the build you're running, and be
listed for the Android app in the Firebase console. Debug and release builds
are signed with different keys, so add both. With Play App Signing, Google
Play re-signs the release, so also add the SHA-1 of the app signing key from
the Play Console. `./gradlew signingReport` prints the SHA-1 of each of your
build's keys.

If the app also includes the Firebase Android SDK, its own `GenericIdpActivity`
declares the same intent filter. Keep only one of the two.

## Troubleshooting

When the sign-in page fails, it sends an error back to the app instead of a
result, and sign-in throws it:

| Page's error | `AuthErrorCode` |
| --- | --- |
| `auth/invalid-oauth-client-id` | `.invalidClientID` |
| `auth/network-request-failed` | `.webNetworkRequestFailed` |
| `auth/internal-error` | `.webInternalError` |
| Any other | `.webSignInUserInteractionFailure`, with `[<code>] - <message>` as its `NSLocalizedFailureReasonErrorKey` |

Errors about the app ID, client ID, package name or certificate mean the page
didn't accept how the app identified itself. Check the setup above, then
[What's unverified](#whats-unverified). If the user closes the page,
sign-in throws `.webContextCancelled`.

## What's unverified

The flows above have been tested against the Auth emulator's sign-in page,
which redirects the same way the production page does. Some details of the
production page are still unverified:

- **App IDs on Windows and Linux.** Firebase may accept an `appId` there only
  for an iOS app in the project, or only one whose bundle ID matches. If
  sign-in fails with an invalid app ID or client ID, use an iOS app's
  `FirebaseOptions` for Auth.
- **Sign in with Apple off Apple platforms.** The emulator warns that the page
  supports `apple.com` with an iOS bundle ID only in the emulator. Production
  may require an Android identity.
- **Android.** The page's `publicKey` parameter is a placeholder, because no
  encryption is used. The certificate's SHA-1 is sent as lowercase hexadecimal
  without colons.
