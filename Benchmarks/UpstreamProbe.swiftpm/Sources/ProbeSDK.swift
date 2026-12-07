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

@preconcurrency import FirebaseCore
@preconcurrency import FirebaseDatabase

/// The Database the probe measures: firebase-ios-sdk's, as an app uses it,
/// at the release in Package.swift. Everything is upstream's: the
/// connection, its reconnects and its WebSocket.
enum ProbeSDK {
    static let name = "firebase-ios-sdk \(FirebaseVersion())"
    static let transports: [ProbeTransport] = [.upstreamSDK]
    /// Upstream has no switch for its reconnect logic.
    static let hasChecks = false

    /// The app for each database URL.
    @MainActor private static var appNames: [String: String] = [:]

    @MainActor
    static func connect(
        to target: Target, transport: ProbeTransport, checks: Bool, pingPath: String, model: ProbeModel
    ) -> any ProbeSession {
        UpstreamSession(database: database(for: target), pingPath: pingPath, model: model)
    }

    @MainActor
    private static func database(for target: Target) -> Database {
        let key = "\(target.databaseURL) \(target.emulator.map { "\($0.host):\($0.port)" } ?? "")"
        let name = appNames[key] ?? "probe-\(appNames.count)"
        appNames[key] = name
        if let app = FirebaseApp.app(name: name) {
            let database = Database.database(app: app, url: target.databaseURL)
            database.goOnline()
            return database
        }
        let options = FirebaseOptions(googleAppID: "1:123456789000:ios:0123456789abcdef", gcmSenderID: "123456789000")
        options.projectID = target.namespace
        options.apiKey = "probe"
        options.databaseURL = target.databaseURL
        FirebaseApp.configure(name: name, options: options)
        let database = Database.database(app: FirebaseApp.app(name: name)!, url: target.databaseURL)
        if let emulator = target.emulator {
            database.useEmulator(withHost: emulator.host, port: emulator.port)
        }
        return database
    }
}

/// Listens to `.info/connected` and the ping location with `observe`, as
/// apps did. Upstream calls back on the main queue.
@MainActor
private final class UpstreamSession: ProbeSession {
    private let database: Database
    private var observers: [(DatabaseReference, DatabaseHandle)] = []

    init(database: Database, pingPath: String, model: ProbeModel) {
        self.database = database
        let failed: (any Error) -> Void = { [weak model] error in
            MainActor.assumeIsolated { model?.failed("\(error)") }
        }
        let connected = database.reference(withPath: ".info/connected")
        observers.append((connected, connected.observe(.value, with: { [weak model] snapshot in
            let value = snapshot.value as? Bool ?? false
            MainActor.assumeIsolated { model?.connectionChanged(value) }
        }, withCancel: failed)))
        let ping = database.reference(withPath: pingPath)
        observers.append((ping, ping.observe(.value, with: { [weak model] snapshot in
            let nonce = snapshot.childSnapshot(forPath: "nonce").value as? String
            MainActor.assumeIsolated { model?.received(nonce) }
        }, withCancel: failed)))
    }

    /// Upstream's WebSocket can't be asked.
    var transportSnapshot: String? { nil }

    func stop() {
        for (reference, handle) in observers {
            reference.removeObserver(withHandle: handle)
        }
        observers = []
        database.goOffline()
    }
}
