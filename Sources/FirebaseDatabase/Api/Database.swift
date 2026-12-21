// Copyright 2017 Google LLC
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

import Foundation
@_exported import FirebaseCore
import Synchronization

/// A small wrapper so a `weak` reference can be stored inside a `Mutex`.
private struct WeakAppRef: @unchecked Sendable {
    weak var value: FirebaseApp?
    init(_ value: FirebaseApp?) { self.value = value }
}

/**
 * The entry point for accessing a Firebase Database.  You can get an instance
 * by calling [FIRDatabase database]. To access a location in the database and
 * read or write data, use [FIRDatabase reference].
 */
// XXX TODO: Unchecked Sendable
public final class Database:  Sendable {
    private var repo: FRepo? { _repo.withLock { $0 }}
    private let _repo: Mutex<FRepo?> = .init(nil)
    private var repoInfo: FRepoInfo { _repoInfo.withLock { $0 } }
    private let _repoInfo: Mutex<FRepoInfo>
    public var config: DatabaseConfig {
        get { _config.withLock { $0 } }
        set { _config.withLock { $0 = newValue } }
    }

    private let _config: Mutex<DatabaseConfig>

    /**
     * Gets the instance of FIRDatabase for the default FIRApp.
     *
     * @return A FIRDatabase instance.
     */
    public class func database() -> Database {

        if !FirebaseApp.isDefaultAppConfigured {
            fatalError("The default FirebaseApp instance must be configured before the default Database instance can be initialized. One way to ensure this is to call `FirebaseApp.configure()` in the App Delegate's `application(_:didFinishLaunchingWithOptions:)` (or the `@main` struct's initializer in SwiftUI).")
        }
        return Database.database(app: FirebaseApp.defaultApp!)
    }

    /**
     * Gets a FirebaseDatabase instance for the specified URL.
     *
     * @param url The URL to the Firebase Database instance you want to access.
     * @return A FIRDatabase instance.
     */
    public class func database(url: String) -> Database {
        guard let app = FirebaseApp.defaultApp else {
            fatalError("Failed to get default Firebase Database instance. Must call `[FIRApp configure]` (`FirebaseApp.configure()` in Swift) before using Firebase Database.")
        }
        return Database.database(app: app, url: url)
    }

    /**
     * Gets a FirebaseDatabase instance for the specified URL, using the specified
     * FirebaseApp.
     *
     * @param app The FIRApp to get a FIRDatabase for.
     * @param url The URL to the Firebase Database instance you want to access.
     * @return A FIRDatabase instance.
     */
    public class func database(app: FirebaseApp, url: String) -> Database {
        app.component(DatabaseComponent.self).databaseForApp(app, URL: url)
    }

    /**
     * Gets an instance of FIRDatabase for a specific FIRApp.
     *
     * @param app The FIRApp to get a FIRDatabase for.
     * @return A FIRDatabase instance.
     */
    public class func database(app: FirebaseApp) -> Database {
        let url: String
        if let dbURL = app.options.databaseURL {
            url = dbURL
        } else {
            guard let projectID = app.options.projectID else {
                fatalError("Can't determine Firebase Database URL. Be sure to include a Project ID when calling `FirebaseApp.configure()`.")
            }
            FFLog("I-RDB024002", "Using default host for project \(projectID)")
            url = "https://\(projectID)-default-rtdb.firebaseio.com"
        }
        return Database.database(app: app, url: url)
    }

    /** The FIRApp instance to which this FIRDatabase belongs. */
    public var app: FirebaseApp? { _app.withLock { $0.value } }
    private let _app: Mutex<WeakAppRef>

    /**
     * Gets a FIRDatabaseReference for the root of your Firebase Database.
     */
    public func reference() -> DatabaseReference {
        let repo = ensureRepo()
        return DatabaseReference(repo: repo, path: .empty)
    }

    /**
     * Gets a FIRDatabaseReference for the provided path.
     *
     * @param path Path to a location in your Firebase Database.
     * @return A FIRDatabaseReference pointing to the specified path.
     */
    public func reference(withPath path: String) -> DatabaseReference {
        let repo = ensureRepo()
        FValidation.validateFrom("referenceWithPath", validRootPathString: path)
        let childPath = FPath(with: path)
        return DatabaseReference(repo: repo, path: childPath)
    }

    /**
     * Gets a FIRDatabaseReference for the provided URL.  The URL must be a URL to a
     * path within this Firebase Database.  To create a FIRDatabaseReference to a
     * different database, create a FIRApp with a FIROptions object configured with
     * the appropriate database URL.
     *
     * @param databaseUrl A URL to a path within your database.
     * @return A FIRDatabaseReference for the provided URL.
     */
    public func reference(fromURL databaseUrl: String) -> DatabaseReference {
        let repo = ensureRepo()
        let parsedUrl = FUtilities.parseUrl(databaseUrl)
        FValidation.validateFrom("referenceFromURL:", validURL: parsedUrl)
        let isInvalidHost = !parsedUrl.repoInfo.isCustomHost && repoInfo.host != parsedUrl.repoInfo.host
        if isInvalidHost {
            fatalError("Invalid URL (\(databaseUrl)) passed to getReference(). URL was expected to match configured Database URL: \(repoInfo.host)")
        }
        return DatabaseReference(repo: repo, path: parsedUrl.path)
    }

    /**
     * The Firebase Database client automatically queues writes and sends them to
     * the server at the earliest opportunity, depending on network connectivity. In
     * some cases (e.g. offline usage) there may be a large number of writes waiting
     * to be sent. Calling this method will purge all outstanding writes so they are
     * abandoned.
     *
     * All writes will be purged, including transactions and onDisconnect writes.
     * The writes will be rolled back locally, perhaps triggering events for
     * affected event listeners, and the client will not (re-)send them to the
     * Firebase Database backend.
     */
    public func purgeOutstandingWrites() {
        let repo = ensureRepo()

        repo.enqueue { $0.purgeOutstandingWrites() }
    }

    /**
     * Shuts down our connection to the Firebase Database backend until goOnline is
     * called.
     */
    public func goOffline() {
        let repo = ensureRepo()

        repo.enqueue { $0.interrupt() }
    }

    /**
     * Resumes our connection to the Firebase Database backend after a previous
     * goOffline call.
     */
    public func goOnline() {
        let repo = ensureRepo()

        repo.enqueue { $0.resume() }
    }

    /**
     * The Firebase Database client will cache synchronized data and keep track of
     * all writes you've initiated while your application is running. It seamlessly
     * handles intermittent network connections and re-sends write operations when
     * the network connection is restored.
     *
     * However by default your write operations and cached data are only stored
     * in-memory and will be lost when your app restarts.  By setting this value to
     * `YES`, the data will be persisted to on-device (disk) storage and will thus
     * be available again when the app is restarted (even when there is no network
     * connectivity at that time). Note that this property must be set before
     * creating your first Database reference and only needs to be called once per
     * application.
     *
     */
    public var isPersistenceEnabled: Bool {
        set {
            assertUnfrozen("setPersistenceEnabled")
            config.persistenceEnabled = newValue
        }

        get {
            config.persistenceEnabled
        }
    }

    /**
     * By default the Firebase Database client will use up to 10MB of disk space to
     * cache data. If the cache grows beyond this size, the client will start
     * removing data that hasn't been recently used. If you find that your
     * application caches too little or too much data, call this method to change
     * the cache size. This property must be set before creating your first
     * FIRDatabaseReference and only needs to be called once per application.
     *
     * Note that the specified cache size is only an approximation and the size on
     * disk may temporarily exceed it at times. Cache sizes smaller than 1 MB or
     * greater than 100 MB are not supported.
     */
    public var persistenceCacheSizeBytes: Int {
        set {
            assertUnfrozen("setPersistenceCacheSizeBytes")
            config.persistenceCacheSizeBytes = newValue
        }
        get {
            config.persistenceCacheSizeBytes
        }
    }

    /**
     * Opens the WebSocket connections to the server: by default
     * `NIODatabaseTransport` (`URLSessionDatabaseTransport` on watchOS,
     * `WinHTTPDatabaseTransport` on Windows). Set it
     * to another transport, e.g. your own `DatabaseTransport`, before any
     * other usage of the Database instance.
     */
    public var transport: any DatabaseTransport {
        set {
            assertUnfrozen("setTransport")
            config.transport = newValue
        }
        get {
            config.transport
        }
    }

    /// Whether the connection hears of network changes and of the app
    /// returning to the foreground, and then checks or replaces itself. On by
    /// default. The background probe turns it off to replay upstream 11.2–11.8,
    /// which had no such checks. Set it before any other usage of the
    /// Database instance. Not API.
    @_spi(Benchmarking)
    public var monitorsConnectivity: Bool {
        set {
            assertUnfrozen("setMonitorsConnectivity")
            config.connectivity = newValue ? platformConnectivityMonitor : nil
        }
        get {
            config.connectivity != nil
        }
    }

    private func assertUnfrozen(_ methodName: String) {
        guard repo == nil else {
            fatalError("Calls to \(methodName) must be made before any other usage of FIRDatabase instance.")
        }
    }

    /// Creates the repo on first use. Under `_repo`'s lock, so that first uses on several
    /// threads at once share one repo rather than each creating one, which `createRepo` rejects.
    @discardableResult
    private func ensureRepo() -> FRepo {
        _repo.withLock { repo in
            if let repo {
                return repo
            }
            let r = FRepoManager.createRepo(repoInfo,
                                            config: &config,
                                            database: self)
            repo = r
            return r
        }
    }

    /**
     * Enables verbose diagnostic logging.
     *
     * @param enabled YES to enable logging, NO to disable.
     */
    public class func setLoggingEnabled(_ enabled: Bool) {
        FUtilities.setLoggingEnabled(enabled)
        FFLog("I-RDB024001", "BUILD Version: \(buildVersion)")
    }

    /** Retrieve the Firebase Database SDK version. */
    public static var sdkVersion: String {
        // XXX TODO: Firebase version should be a define!
        "8.7.0"
    }

    /**
     * Configures the database to use an emulated backend instead of the default
     * remote backend.
     */
    public func useEmulator(withHost host: String, port: Int) {
        useEmulator(host: host, port: port)
    }

    func useEmulator(host: String, port: Int) {
        guard !host.isEmpty else {
            fatalError("Cannot connect to empty host.")
        }
        guard repo == nil else {
            fatalError("Cannot connect to emulator after database initialization. Call useEmulator(host:port:) before creating a database reference or trying to load data.")
        }
        let fullHost = "\(host):\(port)"
        let emulatorInfo = FRepoInfo(info: repoInfo, emulatedHost: fullHost)
        self._repoInfo.withLock { $0 = emulatorInfo }
    }

    init(app: FirebaseApp?, repoInfo: FRepoInfo, config: DatabaseConfig) {
        self._app = .init(WeakAppRef(app))
        self._repoInfo = .init(repoInfo)
        self._config = .init(config)
    }

    class func createDatabaseForTests(_ repoInfo: FRepoInfo, config: DatabaseConfig) -> (Database, FRepo) {
        let db = Database(app: nil, repoInfo: repoInfo, config: config)
        let repo = db.ensureRepo()
        return (db, repo)
    }

    public static var buildVersion: String {
        // TODO: Restore git hash when build moves back to git
        // XXX TODO: No DATE macro in Swift
        let date = "Apr 20 2022"
        return "\(sdkVersion)_\(date)"
    }
}
