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

import FirebaseCore
@_spi(Benchmarking) import FirebaseDatabase

/// The Database the probe measures: the port, with its transports. (The
/// UpstreamProbe app has its own, for firebase-ios-sdk.)
enum ProbeSDK {
    static let name = "firebase-swift"
    static let transports: [ProbeTransport] = [.nio, .networkFramework, .urlSession, .upstreamURLSession]
    /// Whether the connection checks can be turned off.
    static let hasChecks = true

    /// The app for each transport, checks setting and database URL: a
    /// database's settings can't change once it's in use.
    @MainActor private static var appNames: [String: String] = [:]
    /// Reports from the replayed upstream transport, to the model of the
    /// latest session. One for the app's lifetime, as a Database keeps its
    /// transport.
    @MainActor private static weak var model: ProbeModel?
    @MainActor private static let replay = ReplayTracker { message in
        Task { @MainActor in ProbeSDK.model?.transportReported(message) }
    }

    @MainActor
    static func connect(
        to target: Target, transport: ProbeTransport, checks: Bool, pingPath: String, model: ProbeModel
    ) -> any ProbeSession {
        self.model = model
        let database = database(for: target, transport: transport, checks: checks)
        return PortSession(
            database: database, pingPath: pingPath, model: model,
            replay: transport == .upstreamURLSession ? replay : nil
        )
    }

    @MainActor
    private static func database(for target: Target, transport: ProbeTransport, checks: Bool) -> Database {
        let key = "\(transport.rawValue) \(checks) \(target.databaseURL) \(target.emulator.map { "\($0.host):\($0.port)" } ?? "")"
        let name = appNames[key] ?? "probe-\(appNames.count)"
        appNames[key] = name
        if let app = FirebaseApp.app(name: name) {
            let database = Database.database(app: app, url: target.databaseURL)
            database.goOnline()
            return database
        }
        var options = FirebaseOptions(googleAppID: "1:1:ios:1", gcmSenderID: "1")
        options.projectID = target.namespace
        options.apiKey = "probe"
        options.databaseURL = target.databaseURL
        FirebaseApp.configure(name: name, options: options)
        let database = Database.database(app: FirebaseApp.app(name: name)!, url: target.databaseURL)
        if let emulator = target.emulator {
            database.useEmulator(withHost: emulator.host, port: emulator.port)
        }
        database.transport = switch transport {
        case .nio: NIODatabaseTransport()
        case .networkFramework: NIOTSDatabaseTransport()
        case .urlSession: URLSessionDatabaseTransport()
        case .upstreamURLSession, .upstreamSDK: UpstreamReplayTransport(tracker: replay)
        }
        database.monitorsConnectivity = checks
        return database
    }
}

/// Listens to `.info/connected` and the ping location with the port's
/// async sequences.
@MainActor
private final class PortSession: ProbeSession {
    private let database: Database
    private let replay: ReplayTracker?
    private var listeners: [Task<Void, Never>] = []

    init(database: Database, pingPath: String, model: ProbeModel, replay: ReplayTracker?) {
        self.database = database
        self.replay = replay
        let connected = database.reference().child(".info/connected")
        listeners.append(Task { [weak model] in
            do {
                for try await snapshot in connected.values() {
                    model?.connectionChanged(snapshot.value as? Bool ?? false)
                }
            } catch {
                model?.failed("\(error)")
            }
        })
        let ping = database.reference().child(pingPath)
        listeners.append(Task { [weak model] in
            do {
                for try await snapshot in ping.values() {
                    model?.received(snapshot.childSnapshot(forPath: "nonce").value as? String)
                }
            } catch {
                model?.failed("\(error)")
            }
        })
    }

    var transportSnapshot: String? { replay?.snapshot }

    func stop() {
        listeners.forEach { $0.cancel() }
        database.goOffline()
    }
}
