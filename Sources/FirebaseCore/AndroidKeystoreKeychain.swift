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
  import Android
  import CFirebaseJNI
  import Foundation
  import Synchronization

  /// Keeps each item in a file, encrypted with a key in the Android Keystore, which keeps it in
  /// secure hardware where the device has it and never hands it out. The default
  /// `FirebaseKeychain` on Android where it's available (`isAvailable`), with the
  /// `AndroidKeystore` trait (on by default).
  ///
  /// The Keystore is used through JNI, so the process needs a Java VM: apps have one, but
  /// executables run from a shell don't, and get a `FileKeychain`. On Android 12 (API 31) and
  /// later the VM is found by itself; before, set `javaVM` first.
  ///
  /// Items are encrypted with AES-GCM and a 256-bit key with the alias
  /// `com.google.firebase.keychain`, created on first use, with each item's name authenticated
  /// too. They're kept in `$XDG_DATA_HOME/firebase/android-keystore`, apart from the
  /// `FileKeychain`'s items. Keystore keys don't move to another device, so a restored backup's
  /// items can't be decrypted there: they read as missing, and the user signs in again.
  public struct AndroidKeystoreKeychain: FirebaseKeychain {
    /// The process's Java VM (a `JavaVM *`), for Android before 12 (API 31), where it can't be
    /// found: set it before using Auth or App Check, from `JNI_OnLoad` or your JNI bridge.
    /// On Android 12 and later, nil (the default) finds it.
    public static var javaVM: UnsafeMutableRawPointer? {
      get { UnsafeMutableRawPointer(bitPattern: AndroidKeystore.configuredVM.withLock { $0.vm }) }
      set { AndroidKeystore.configuredVM.withLock { $0.vm = UInt(bitPattern: newValue) } }
    }

    /// Whether the process has a Java VM and the Keystore encrypts and decrypts with the key.
    /// Checked once for each VM.
    public static var isAvailable: Bool { AndroidKeystore.available() != nil }

    /// The directory the items are kept in.
    public let directory: URL
    private let files: SealedFileKeychain

    /// A keychain with items in `directory` (by default `firebase/android-keystore` in
    /// `$XDG_DATA_HOME`), or nil if the Keystore isn't available. Use a directory of its own:
    /// not a `FileKeychain`'s.
    public init?(directory: URL? = nil) {
      guard let keystore = AndroidKeystore.available() else { return nil }
      self.directory = directory ?? Self.defaultDirectory
      files = SealedFileKeychain(directory: self.directory, sealer: keystore)
    }

    public func data(forKey key: String, service: String, accessGroup: String?) throws -> Data? {
      try files.data(forKey: key, service: service, accessGroup: accessGroup)
    }

    public func setData(_ data: Data, forKey key: String, service: String,
                        accessGroup: String?) throws {
      try files.setData(data, forKey: key, service: service, accessGroup: accessGroup)
    }

    public func removeData(forKey key: String, service: String, accessGroup: String?) throws {
      try files.removeData(forKey: key, service: service, accessGroup: accessGroup)
    }

    static var defaultDirectory: URL {
      FileKeychain.defaultDirectory.deletingLastPathComponent()
        .appendingPathComponent("android-keystore", isDirectory: true)
    }
  }

  // MARK: The Keystore, through JNI

  /// AES-GCM with the Keystore's key: what the Kotlin
  /// `Cipher.getInstance("AES/GCM/NoPadding").apply { init(ENCRYPT_MODE, key) }` does, through
  /// JNI. A sealed item is the IV (12 bytes), then the ciphertext and the tag.
  final class AndroidKeystore: KeychainSealer, @unchecked Sendable {
    // @unchecked: `vm` is the process's VM, which lives as long as the process; JNI calls on it
    // are thread-safe.

    static let alias = "com.google.firebase.keychain"
    private static let ivLength = 12
    private static let tagLength = 16

    /// The VM the app set (its address, 0 for none), and the Keystore checked for a VM, if one
    /// was.
    static let configuredVM = Mutex<(vm: UInt, checked: Checked?)>((0, nil))
    struct Checked {
      let vm: UInt
      let keystore: AndroidKeystore?
    }

    /// The Keystore, if there's a VM and a key encrypts and decrypts there. Without a VM, nothing
    /// is remembered, so setting `javaVM` later still works.
    static func available() -> AndroidKeystore? {
      configuredVM.withLock { state in
        guard let vm = UnsafeMutableRawPointer(bitPattern: state.vm) ?? createdVM() else {
          return nil
        }
        if let checked = state.checked, checked.vm == UInt(bitPattern: vm) {
          return checked.keystore
        }
        let keystore = AndroidKeystore(vm: vm)
        let context = Data("availability-check".utf8)
        let works = (try? keystore.open(keystore.seal(Data(), context: context),
                                        context: context)) == Data()
        state.checked = Checked(vm: UInt(bitPattern: vm), keystore: works ? keystore : nil)
        return state.checked?.keystore
      }
    }

    /// The VM the process created, from `JNI_GetCreatedJavaVMs`, which libnativehelper exports to
    /// apps from Android 12 (API 31). Not before: there, libnativehelper's aborts the process
    /// unless its JNI invocation was set up, which processes that don't start Java through it
    /// (app_process on Android 9) haven't.
    private static func createdVM() -> UnsafeMutableRawPointer? {
      typealias GetCreatedJavaVMs = @convention(c) (UnsafeMutablePointer<UnsafeMutableRawPointer?>?,
                                                    jsize, UnsafeMutablePointer<jsize>?) -> jint
      guard deviceAPILevel >= 31,
            let library = dlopen("libnativehelper.so", RTLD_NOW),
            let symbol = dlsym(library, "JNI_GetCreatedJavaVMs")
      else { return nil }
      let getCreatedJavaVMs = unsafeBitCast(symbol, to: GetCreatedJavaVMs.self)
      var vm: UnsafeMutableRawPointer?
      var count: jsize = 0
      guard getCreatedJavaVMs(&vm, 1, &count) == JNI_OK, count > 0 else { return nil }
      return vm
    }

    /// The device's API level (`ro.build.version.sdk`): android_get_device_api_level() is only
    /// in the NDK from API 29.
    private static let deviceAPILevel: Int = {
      var value = [CChar](repeating: 0, count: Int(PROP_VALUE_MAX))
      guard __system_property_get("ro.build.version.sdk", &value) > 0 else { return 0 }
      return Int(String(cString: value)) ?? 0
    }()

    private let vm: UnsafeMutableRawPointer
    /// So that two threads don't both create the key.
    private let keyCreation = Mutex(())

    private init(vm: UnsafeMutableRawPointer) {
      self.vm = vm
    }

    func seal(_ data: Data, context: Data) throws -> Data {
      try withJNI { jni in
        let key = try keyCreation.withLock { _ in try Reference(self.key(jni, create: true)) }.object
        guard let key else { throw Self.error("The Keystore didn't create a key") }
        let cipher = try self.cipher(jni)
        try jni.callVoid(cipher, "javax/crypto/Cipher", "init", "(ILjava/security/Key;)V",
                         [jvalue(i: 1), jvalue(l: key)]) // ENCRYPT_MODE
        try jni.callVoid(cipher, "javax/crypto/Cipher", "updateAAD", "([B)V",
                         [jvalue(l: jni.byteArray(context))])
        let ciphertext = try jni.callObject(cipher, "javax/crypto/Cipher", "doFinal", "([B)[B",
                                            [jvalue(l: jni.byteArray(data))])
        let iv = try jni.callObject(cipher, "javax/crypto/Cipher", "getIV", "()[B")
        let ivData = jni.data(iv)
        guard ivData.count == Self.ivLength else {
          throw Self.error("The cipher's IV has \(ivData.count) bytes, not \(Self.ivLength)")
        }
        return ivData + jni.data(ciphertext)
      }
    }

    func open(_ sealed: Data, context: Data) throws -> Data? {
      guard sealed.count >= Self.ivLength + Self.tagLength else { return nil }
      do {
        return try withJNI { jni -> Data? in
          guard let key = try self.key(jni, create: false) else { return nil }
          let spec = try jni.newObject("javax/crypto/spec/GCMParameterSpec", "(I[B)V",
                                       [jvalue(i: jint(Self.tagLength * 8)),
                                        jvalue(l: jni.byteArray(sealed.prefix(Self.ivLength)))])
          let cipher = try self.cipher(jni)
          try jni.callVoid(cipher, "javax/crypto/Cipher", "init",
                           "(ILjava/security/Key;Ljava/security/spec/AlgorithmParameterSpec;)V",
                           [jvalue(i: 2), jvalue(l: key), jvalue(l: spec)]) // DECRYPT_MODE
          try jni.callVoid(cipher, "javax/crypto/Cipher", "updateAAD", "([B)V",
                           [jvalue(l: jni.byteArray(context))])
          let plaintext = try jni.callObject(cipher, "javax/crypto/Cipher", "doFinal", "([B)[B",
                                             [jvalue(l: jni.byteArray(sealed.dropFirst(Self.ivLength)))])
          return jni.data(plaintext)
        }
      } catch let error as JavaException where error.meansTheKeyIsGone {
        return nil
      }
    }

    /// The key, created if it isn't there and `create` is true.
    private func key(_ jni: JNI, create: Bool) throws -> jobject? {
      let keyStore = try jni.callStaticObject(
        "java/security/KeyStore", "getInstance", "(Ljava/lang/String;)Ljava/security/KeyStore;",
        [jvalue(l: jni.string("AndroidKeyStore"))]
      )
      try jni.callVoid(keyStore, "java/security/KeyStore", "load",
                       "(Ljava/security/KeyStore$LoadStoreParameter;)V", [jvalue(l: nil)])
      if let key = try jni.callObject(keyStore, "java/security/KeyStore", "getKey",
                                      "(Ljava/lang/String;[C)Ljava/security/Key;",
                                      [jvalue(l: jni.string(Self.alias)), jvalue(l: nil)]) {
        return key
      }
      guard create else { return nil }

      let builderClass = "android/security/keystore/KeyGenParameterSpec$Builder"
      let builderType = "Landroid/security/keystore/KeyGenParameterSpec$Builder;"
      let builder = try jni.newObject(builderClass, "(Ljava/lang/String;I)V",
                                      [jvalue(l: jni.string(Self.alias)),
                                       jvalue(i: 3)]) // PURPOSE_ENCRYPT | PURPOSE_DECRYPT
      _ = try jni.callObject(builder, builderClass, "setBlockModes", "([Ljava/lang/String;)\(builderType)",
                             [jvalue(l: jni.stringArray(["GCM"]))])
      _ = try jni.callObject(builder, builderClass, "setEncryptionPaddings",
                             "([Ljava/lang/String;)\(builderType)",
                             [jvalue(l: jni.stringArray(["NoPadding"]))])
      _ = try jni.callObject(builder, builderClass, "setKeySize", "(I)\(builderType)",
                             [jvalue(i: 256)])
      let spec = try jni.callObject(builder, builderClass, "build",
                                    "()Landroid/security/keystore/KeyGenParameterSpec;")

      let generator = try jni.callStaticObject(
        "javax/crypto/KeyGenerator", "getInstance",
        "(Ljava/lang/String;Ljava/lang/String;)Ljavax/crypto/KeyGenerator;",
        [jvalue(l: jni.string("AES")), jvalue(l: jni.string("AndroidKeyStore"))]
      )
      try jni.callVoid(generator, "javax/crypto/KeyGenerator", "init",
                       "(Ljava/security/spec/AlgorithmParameterSpec;)V", [jvalue(l: spec)])
      return try jni.callObject(generator, "javax/crypto/KeyGenerator", "generateKey",
                                "()Ljavax/crypto/SecretKey;")
    }

    private func cipher(_ jni: JNI) throws -> jobject? {
      try jni.callStaticObject("javax/crypto/Cipher", "getInstance",
                               "(Ljava/lang/String;)Ljavax/crypto/Cipher;",
                               [jvalue(l: jni.string("AES/GCM/NoPadding"))])
    }

    /// Runs `body` with the thread's JNIEnv, attaching the thread to the VM for the call if it
    /// isn't, in a local frame that frees the references it makes.
    private func withJNI<Result>(_ body: (JNI) throws -> Result) throws -> Result {
      let vm = vm.assumingMemoryBound(to: JavaVM?.self)
      guard let invoke = vm.pointee?.pointee else { throw Self.error("No Java VM") }
      var environment: UnsafeMutableRawPointer?
      var attached = false
      switch invoke.GetEnv(vm, &environment, JNI_VERSION_1_6) {
      case JNI_OK:
        break
      case JNI_EDETACHED:
        var attachedEnvironment: UnsafeMutablePointer<JNIEnv?>?
        guard invoke.AttachCurrentThread(vm, &attachedEnvironment, nil) == JNI_OK,
              let attachedEnvironment
        else { throw Self.error("Attaching the thread to the Java VM failed") }
        environment = UnsafeMutableRawPointer(attachedEnvironment)
        attached = true
      case let status:
        throw Self.error("GetEnv failed (\(status))")
      }
      defer { if attached { _ = invoke.DetachCurrentThread(vm) } }
      guard let environment else { throw Self.error("No JNIEnv") }
      let jni = JNI(environment: environment.assumingMemoryBound(to: JNIEnv?.self))
      guard jni.functions.PushLocalFrame(jni.environment, 32) == JNI_OK else {
        jni.functions.ExceptionClear(jni.environment)
        throw Self.error("PushLocalFrame failed")
      }
      defer { _ = jni.functions.PopLocalFrame(jni.environment, nil) }
      return try body(jni)
    }

    static func error(_ message: String) -> NSError {
      NSError(domain: "com.firebase.keychain.androidkeystore", code: 0,
              userInfo: [NSLocalizedFailureReasonErrorKey: message])
    }
  }

  /// A local reference, out of the lock it was made in: it's only used on the thread that made
  /// it, in the same local frame.
  struct Reference: @unchecked Sendable {
    let object: jobject?
    init(_ object: jobject?) { self.object = object }
  }

  /// A Java exception, cleared and turned into a Swift error.
  struct JavaException: Error, CustomStringConvertible {
    let className: String
    /// `Throwable.toString()`: the class name and the message.
    let description: String

    /// The exceptions for a key that's gone, or data it didn't seal.
    var meansTheKeyIsGone: Bool {
      ["javax.crypto.AEADBadTagException",
       "android.security.keystore.KeyPermanentlyInvalidatedException",
       "java.security.UnrecoverableKeyException"].contains(className)
    }
  }

  /// The JNI calls the Keystore needs, each checked for a Java exception.
  struct JNI {
    let environment: UnsafeMutablePointer<JNIEnv?>
    var functions: JNINativeInterface { environment.pointee!.pointee }

    func newObject(_ className: String, _ signature: String, _ arguments: [jvalue]) throws -> jobject {
      let type = try findClass(className)
      let constructor = functions.GetMethodID(environment, type, "<init>", signature)
      try check()
      let object = arguments.withUnsafeBufferPointer {
        functions.NewObjectA(environment, type, constructor, $0.baseAddress)
      }
      try check()
      guard let object else { throw AndroidKeystore.error("new \(className) returned null") }
      return object
    }

    func callObject(_ object: jobject?, _ className: String, _ name: String, _ signature: String,
                    _ arguments: [jvalue] = []) throws -> jobject? {
      let method = try methodID(className, name, signature)
      let result = arguments.withUnsafeBufferPointer {
        functions.CallObjectMethodA(environment, object, method, $0.baseAddress)
      }
      try check()
      return result
    }

    func callVoid(_ object: jobject?, _ className: String, _ name: String, _ signature: String,
                  _ arguments: [jvalue] = []) throws {
      let method = try methodID(className, name, signature)
      arguments.withUnsafeBufferPointer {
        functions.CallVoidMethodA(environment, object, method, $0.baseAddress)
      }
      try check()
    }

    func callStaticObject(_ className: String, _ name: String, _ signature: String,
                          _ arguments: [jvalue] = []) throws -> jobject? {
      let type = try findClass(className)
      let method = functions.GetStaticMethodID(environment, type, name, signature)
      try check()
      let result = arguments.withUnsafeBufferPointer {
        functions.CallStaticObjectMethodA(environment, type, method, $0.baseAddress)
      }
      try check()
      return result
    }

    func string(_ string: String) throws -> jstring? {
      let result = functions.NewStringUTF(environment, string)
      try check()
      return result
    }

    func stringArray(_ strings: [String]) throws -> jobjectArray? {
      let array = functions.NewObjectArray(environment, jsize(strings.count),
                                           try findClass("java/lang/String"), nil)
      try check()
      for (index, string) in strings.enumerated() {
        functions.SetObjectArrayElement(environment, array, jsize(index), try self.string(string))
        try check()
      }
      return array
    }

    func byteArray<Bytes: DataProtocol>(_ bytes: Bytes) throws -> jbyteArray? {
      let contiguous = [UInt8](bytes)
      let array = functions.NewByteArray(environment, jsize(contiguous.count))
      try check()
      contiguous.withUnsafeBytes {
        functions.SetByteArrayRegion(environment, array, 0, jsize(contiguous.count),
                                     $0.baseAddress?.assumingMemoryBound(to: jbyte.self))
      }
      try check()
      return array
    }

    func data(_ array: jobject?) -> Data {
      guard let array else { return Data() }
      let count = Int(functions.GetArrayLength(environment, array))
      var bytes = [UInt8](repeating: 0, count: count)
      bytes.withUnsafeMutableBytes {
        functions.GetByteArrayRegion(environment, array, 0, jsize(count),
                                     $0.baseAddress?.assumingMemoryBound(to: jbyte.self))
      }
      return Data(bytes)
    }

    private func findClass(_ name: String) throws -> jclass {
      let type = functions.FindClass(environment, name)
      try check()
      guard let type else { throw AndroidKeystore.error("No class \(name)") }
      return type
    }

    private func methodID(_ className: String, _ name: String, _ signature: String) throws -> jmethodID? {
      let method = functions.GetMethodID(environment, try findClass(className), name, signature)
      try check()
      return method
    }

    /// Throws the pending Java exception, if there is one, and clears it.
    private func check() throws {
      guard functions.ExceptionCheck(environment) != 0 else { return }
      let throwable = functions.ExceptionOccurred(environment)
      functions.ExceptionClear(environment)
      throw JavaException(
        className: describe(throwable, "java/lang/Object", "getClass", "()Ljava/lang/Class;",
                            then: ("java/lang/Class", "getName")) ?? "java.lang.Throwable",
        description: describe(throwable, "java/lang/Throwable", "toString", "()Ljava/lang/String;")
          ?? "A Java exception"
      )
    }

    /// Calls a method returning a String (or, with `then`, an object to call one on), without
    /// throwing: for describing an exception.
    private func describe(_ object: jobject?, _ className: String, _ name: String,
                          _ signature: String, then: (String, String)? = nil) -> String? {
      var result = call(object, className, name, signature)
      if let (nextClass, nextName) = then {
        result = call(result, nextClass, nextName, "()Ljava/lang/String;")
      }
      guard let result, let characters = functions.GetStringUTFChars(environment, result, nil)
      else { return nil }
      defer { functions.ReleaseStringUTFChars(environment, result, characters) }
      return String(cString: characters)
    }

    private func call(_ object: jobject?, _ className: String, _ name: String,
                      _ signature: String) -> jobject? {
      guard let object, let type = functions.FindClass(environment, className),
            let method = functions.GetMethodID(environment, type, name, signature)
      else {
        functions.ExceptionClear(environment)
        return nil
      }
      let result = functions.CallObjectMethodA(environment, object, method, nil)
      if functions.ExceptionCheck(environment) != 0 {
        functions.ExceptionClear(environment)
        return nil
      }
      return result
    }
  }
#endif
