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

import Foundation
#if canImport(Network)
    import Network
#endif
#if os(iOS) || os(tvOS) || os(visionOS)
    import UIKit
#elseif os(watchOS)
    import WatchKit
#endif

/// Tells the connection when the network may have changed: when a network
/// path becomes usable, and when the app returns to the foreground. The
/// connection then retries at once if it's disconnected, and checks that
/// it's still alive if it's connected. When the network is gone, or the
/// interface the path preferred went away, the connection is dead: it's
/// replaced at once.
protocol ConnectivityMonitor: Sendable {
    /// Yields on each change; finishes when cancelled.
    func changes() -> AsyncStream<NetworkChange>
}

enum NetworkChange: Sendable, Equatable {
    /// A new path, or the app returned to the foreground: the connection may
    /// have died meanwhile.
    case mayHaveChanged
    /// The network is gone, or the interface the previous path preferred
    /// (Wi-Fi, when it's turned off): a connection over it is dead, even if a
    /// POSIX socket doesn't notice.
    case connectionLost
    /// A usable path after none: an attempt made while offline can hang
    /// until it times out, so it starts over.
    case networkReturned
}

/// The platform's monitor: Network framework paths and app foregrounding on
/// Apple platforms; none elsewhere.
var platformConnectivityMonitor: (any ConnectivityMonitor)? {
    #if canImport(Network)
        SystemConnectivityMonitor()
    #else
        nil
    #endif
}

#if canImport(Network)
    struct SystemConnectivityMonitor: ConnectivityMonitor {
        private static let queue = DispatchQueue(label: "com.google.firebase.database.connectivity")

        func changes() -> AsyncStream<NetworkChange> {
            AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
                // Unlike SCNetworkReachability, this sees changes between
                // usable paths too (e.g. Wi-Fi to cellular), after which the
                // old connection may be dead.
                let monitor = NWPathMonitor()
                let state = PathState()
                monitor.pathUpdateHandler = { path in
                    guard let change = state.change(to: path) else { return }
                    switch change {
                    case .mayHaveChanged:
                        FFLog("I-RDB034014", "Network path changed. Checking the connection")
                    case .connectionLost:
                        FFLog("I-RDB034015", "The network or its interface went away. Reconnecting")
                    case .networkReturned:
                        FFLog("I-RDB034016", "The network is back. Reconnecting")
                    }
                    continuation.yield(change)
                }
                monitor.start(queue: Self.queue)

                #if os(iOS) || os(tvOS) || os(visionOS) || os(watchOS)
                    let foreground = Task { @MainActor in
                        #if os(watchOS)
                            let name = WKApplication.willEnterForegroundNotification
                        #else
                            let name = UIApplication.willEnterForegroundNotification
                        #endif
                        for await _ in NotificationCenter.default.notifications(named: name).map({ _ in () }) {
                            continuation.yield(.mayHaveChanged)
                        }
                    }
                #endif
                continuation.onTermination = { _ in
                    monitor.cancel()
                    #if os(iOS) || os(tvOS) || os(visionOS) || os(watchOS)
                        foreground.cancel()
                    #endif
                }
            }
        }
    }

    /// The last path seen, to skip the first update (the current path) and
    /// updates that change nothing.
    private final class PathState: @unchecked Sendable {
        // Only used on the monitor's serial queue.
        private var last: NWPath?
        /// The interface the last usable path preferred.
        private var preferred: String?

        func change(to path: NWPath) -> NetworkChange? {
            let interfaces = path.status == .satisfied ? path.availableInterfaces.map(\.name) : nil
            defer {
                last = path
                if let interfaces { preferred = interfaces.first }
            }
            guard let last, last != path else { return nil }
            return NetworkChange(from: last.status == .satisfied ? preferred : nil, to: interfaces)
        }
    }
#endif

extension NetworkChange {
    /// The change from a usable path that preferred `preferred` (nil if the
    /// last path wasn't usable) to one with `interfaces` (nil if it isn't
    /// usable); nil if the connection needn't hear of it.
    init?(from preferred: String?, to interfaces: [String]?) {
        guard let interfaces else {
            // Gone offline: the connection can't work. (From offline to
            // offline, nothing changed.)
            guard preferred != nil else { return nil }
            self = .connectionLost
            return
        }
        // (A usable path that lists no interfaces says nothing about them.)
        if preferred == nil {
            self = .networkReturned
        } else if let preferred, !interfaces.isEmpty, !interfaces.contains(preferred) {
            self = .connectionLost
        } else {
            self = .mayHaveChanged
        }
    }
}
