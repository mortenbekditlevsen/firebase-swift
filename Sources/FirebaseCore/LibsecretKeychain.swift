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

#if os(Linux) && Libsecret
  import Foundation
  #if canImport(Glibc)
    import Glibc
  #elseif canImport(Musl)
    import Musl
  #endif

  /// Keeps items in the Secret Service (GNOME Keyring, KWallet), through libsecret: encrypted
  /// with the user's login password, and locked when they log out. The default `FirebaseKeychain`
  /// on Linux where it's available (`isAvailable`), with the `Libsecret` trait (on by default).
  ///
  /// libsecret is loaded when it's first needed (`dlopen`), so neither building nor running
  /// needs it: without it, or without a Secret Service (servers, containers, sessions without
  /// D-Bus), the default is a `FileKeychain`.
  ///
  /// Items are passwords with the attributes `service`, `key` and `accessGroup` ("" for nil) in
  /// the schema `com.google.firebase.Keychain`, labelled "Firebase <service> <key>", in the
  /// default collection. The data is stored Base64-encoded.
  public struct LibsecretKeychain: FirebaseKeychain {
    /// Whether libsecret can be loaded and the Secret Service stores items. Checked once, by
    /// storing and removing an item: a lookup also works without a default collection, where
    /// storing fails.
    public static var isAvailable: Bool { Libsecret.available != nil }

    /// A keychain in the Secret Service, or nil if it isn't available.
    public init?() {
      guard Libsecret.available != nil else { return nil }
    }

    public func data(forKey key: String, service: String, accessGroup: String?) throws -> Data? {
      let library = try Libsecret.library()
      guard let password = try library.lookup(attributes(key, service, accessGroup)) else {
        return nil
      }
      guard let data = Data(base64Encoded: password) else {
        throw Libsecret.error("The item for \(key) isn't Base64")
      }
      return data
    }

    public func setData(_ data: Data, forKey key: String, service: String,
                        accessGroup: String?) throws {
      try Libsecret.library().store(attributes(key, service, accessGroup),
                                    label: "Firebase \(service) \(key)",
                                    password: data.base64EncodedString())
    }

    public func removeData(forKey key: String, service: String, accessGroup: String?) throws {
      try Libsecret.library().clear(attributes(key, service, accessGroup))
    }

    private func attributes(_ key: String, _ service: String,
                            _ accessGroup: String?) -> [String: String] {
      ["service": service, "key": key, "accessGroup": accessGroup ?? ""]
    }
  }

  /// libsecret's functions (and the few of GLib's it needs), looked up in the loaded library.
  final class Libsecret: @unchecked Sendable {
    // @unchecked: only immutable function pointers and the schema, which libsecret only reads.

    /// The library, if it loaded and the Secret Service stored and removed an item.
    static let available: Libsecret? = {
      guard let library = Libsecret() else { return nil }
      let attributes = ["service": "com.google.firebase.availability-check", "key": "",
                        "accessGroup": ""]
      do {
        try library.store(attributes, label: "Firebase availability check", password: "")
        try library.clear(attributes)
        return library
      } catch {
        return nil
      }
    }()

    static func library() throws -> Libsecret {
      guard let available else { throw error("The Secret Service isn't available") }
      return available
    }

    static func error(_ message: String) -> NSError {
      NSError(domain: "com.firebase.keychain.libsecret", code: 0,
              userInfo: [NSLocalizedFailureReasonErrorKey: message])
    }

    // GLib's and libsecret's C types, as far as these calls need them.
    private typealias Pointer = UnsafeMutableRawPointer
    private typealias CString = UnsafePointer<CChar>
    private typealias HashFunction = @convention(c) (UnsafeRawPointer?) -> UInt32
    private typealias EqualFunction = @convention(c) (UnsafeRawPointer?, UnsafeRawPointer?) -> Int32
    private typealias DestroyFunction = @convention(c) (Pointer?) -> Void
    /// A `GError *`: a quark (`guint32`), a code (`gint`) and a message (`gchar *`), at
    /// offsets 0, 4 and 8.
    private typealias GError = UnsafeMutableRawPointer
    private typealias ErrorOut = UnsafeMutablePointer<GError?>
    private typealias HashTableNew = @convention(c) (HashFunction?, EqualFunction?,
                                                     DestroyFunction?, DestroyFunction?) -> Pointer?
    private typealias HashTableInsert = @convention(c) (Pointer?, Pointer?, Pointer?) -> Int32
    private typealias HashTableUnref = @convention(c) (Pointer?) -> Void
    private typealias StringDuplicate = @convention(c) (CString?) -> UnsafeMutablePointer<CChar>?
    private typealias ErrorFree = @convention(c) (GError?) -> Void
    private typealias SchemaNew = @convention(c) (CString?, Int32, Pointer?) -> Pointer?
    private typealias PasswordStore = @convention(c) (Pointer?, Pointer?, CString?, CString?,
                                                      CString?, Pointer?, ErrorOut?) -> Int32
    private typealias PasswordLookup = @convention(c) (Pointer?, Pointer?, Pointer?, ErrorOut?)
      -> UnsafeMutablePointer<CChar>?
    private typealias PasswordFree = @convention(c) (UnsafeMutablePointer<CChar>?) -> Void
    private typealias PasswordClear = @convention(c) (Pointer?, Pointer?, Pointer?, ErrorOut?)
      -> Int32

    private let gHashTableNew: HashTableNew
    private let gHashTableInsert: HashTableInsert
    private let gHashTableUnref: HashTableUnref
    private let gStrHash: HashFunction
    private let gStrEqual: EqualFunction
    private let gStrdup: StringDuplicate
    private let gFree: DestroyFunction
    private let gErrorFree: ErrorFree
    private let secretPasswordStore: PasswordStore
    private let secretPasswordLookup: PasswordLookup
    private let secretPasswordFree: PasswordFree
    private let secretPasswordClear: PasswordClear
    /// The schema, made once and kept for the process.
    private let schema: Pointer

    private init?() {
      guard let handle = dlopen("libsecret-1.so.0", RTLD_NOW | RTLD_LOCAL) else { return nil }
      // dlsym on libsecret's handle finds GLib's functions too, in its dependencies.
      func function<T>(_ name: String, _: T.Type) -> T? {
        dlsym(handle, name).map { unsafeBitCast($0, to: T.self) }
      }
      guard let hashTableNew = function("g_hash_table_new_full", HashTableNew.self),
            let hashTableInsert = function("g_hash_table_insert", HashTableInsert.self),
            let hashTableUnref = function("g_hash_table_unref", HashTableUnref.self),
            let strHash = function("g_str_hash", HashFunction.self),
            let strEqual = function("g_str_equal", EqualFunction.self),
            let strdup = function("g_strdup", StringDuplicate.self),
            let free = function("g_free", DestroyFunction.self),
            let errorFree = function("g_error_free", ErrorFree.self),
            let schemaNew = function("secret_schema_newv", SchemaNew.self),
            let store = function("secret_password_storev_sync", PasswordStore.self),
            let lookup = function("secret_password_lookupv_sync", PasswordLookup.self),
            let passwordFree = function("secret_password_free", PasswordFree.self),
            let clear = function("secret_password_clearv_sync", PasswordClear.self)
      else {
        dlclose(handle)
        return nil
      }
      // The attributes' types: SECRET_SCHEMA_ATTRIBUTE_STRING is 0, a null value.
      guard let types = hashTableNew(strHash, strEqual, free, nil) else { return nil }
      defer { hashTableUnref(types) }
      for name in ["service", "key", "accessGroup"] {
        _ = hashTableInsert(types, strdup(name), nil)
      }
      // SECRET_SCHEMA_NONE: the schema's name is matched too.
      guard let schema = schemaNew("com.google.firebase.Keychain", 0, types) else { return nil }
      self.schema = schema
      gHashTableNew = hashTableNew
      gHashTableInsert = hashTableInsert
      gHashTableUnref = hashTableUnref
      gStrHash = strHash
      gStrEqual = strEqual
      gStrdup = strdup
      gFree = free
      gErrorFree = errorFree
      secretPasswordStore = store
      secretPasswordLookup = lookup
      secretPasswordFree = passwordFree
      secretPasswordClear = clear
    }

    // MARK: Calls

    func lookup(_ attributes: [String: String]) throws -> String? {
      try withAttributes(attributes) { table in
        var error: GError?
        let password = secretPasswordLookup(schema, table, nil, &error)
        try check(error)
        guard let password else { return nil }
        defer { secretPasswordFree(password) }
        return String(cString: password)
      }
    }

    func store(_ attributes: [String: String], label: String, password: String) throws {
      try withAttributes(attributes) { table in
        var error: GError?
        let stored = secretPasswordStore(schema, table, nil, label, password, nil, &error)
        try check(error)
        guard stored != 0 else { throw Self.error("Storing the item failed") }
      }
    }

    /// Removing an item that isn't there isn't an error: libsecret returns false without one.
    func clear(_ attributes: [String: String]) throws {
      try withAttributes(attributes) { table in
        var error: GError?
        _ = secretPasswordClear(schema, table, nil, &error)
        try check(error)
      }
    }

    private func withAttributes<Result>(_ attributes: [String: String],
                                        _ body: (Pointer) throws -> Result) throws -> Result {
      guard let table = gHashTableNew(gStrHash, gStrEqual, gFree, gFree) else {
        throw Self.error("g_hash_table_new_full failed")
      }
      defer { gHashTableUnref(table) }
      for (name, value) in attributes {
        _ = gHashTableInsert(table, gStrdup(name), gStrdup(value))
      }
      return try body(table)
    }

    private func check(_ error: GError?) throws {
      guard let error else { return }
      defer { gErrorFree(error) }
      let code = error.load(fromByteOffset: 4, as: Int32.self)
      let message = error.load(fromByteOffset: 8, as: UnsafePointer<CChar>?.self)
        .map { String(cString: $0) } ?? "unknown error"
      throw NSError(domain: "com.firebase.keychain.libsecret", code: Int(code),
                    userInfo: [NSLocalizedFailureReasonErrorKey: message])
    }
  }
#endif
