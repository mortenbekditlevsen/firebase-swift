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

@testable import FirebaseDatabase
import Testing

/// How a path update reaches the connection: a check, or a new connection
/// when the network (or the interface it preferred) went away. The cases are
/// the background probe's (Docs/DatabasePerformance.md, "On a device").
struct NetworkChangeTests {
    @Test func turningWiFiOffLosesTheConnection() {
        #expect(NetworkChange(from: "en0", to: ["pdp_ip0"]) == .connectionLost)
    }

    @Test func turningWiFiOnKeepsTheConnectionAndChecksIt() {
        // The cellular connection still works; Network.framework's transport
        // moves to Wi-Fi by itself.
        #expect(NetworkChange(from: "pdp_ip0", to: ["en0", "pdp_ip0"]) == .mayHaveChanged)
    }

    @Test func goingOfflineLosesTheConnection() {
        #expect(NetworkChange(from: "en0", to: nil) == .connectionLost)
    }

    @Test func comingBackRestartsAnAttempt() {
        #expect(NetworkChange(from: nil, to: ["en0"]) == .networkReturned)
    }

    @Test func stayingOfflineIsNoChange() {
        #expect(NetworkChange(from: nil, to: nil) == nil)
    }

    @Test func aUsablePathWithoutInterfacesChecks() {
        #expect(NetworkChange(from: "en0", to: []) == .mayHaveChanged)
        #expect(NetworkChange(from: nil, to: []) == .networkReturned)
    }

    @Test func anUpdateOnTheSameInterfaceChecks() {
        #expect(NetworkChange(from: "en0", to: ["en0"]) == .mayHaveChanged)
        #expect(NetworkChange(from: "en0", to: ["utun3", "en0"]) == .mayHaveChanged)
    }
}
