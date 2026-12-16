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
import Foundation
import Testing

/// A database's first use, from several threads at once.
@Suite(.timeLimit(.minutes(1)))
struct DatabaseFirstUseTests {
    /// Each first use of a new instance used to create a repo, and the second creation was
    /// fatal ("createRepo called for Repo that already exists").
    @Test func concurrentFirstUsesShareOneRepo() async {
        for round in 0 ..< 50 {
            var config = FTestHelpers.configForName("first-use-\(round)-\(UUID().uuidString)")
            config.transport = ScriptedServer()
            config.connectivity = nil
            let database = Database(
                app: nil,
                repoInfo: FRepoInfo(host: "first-use-\(round).example.com", isSecure: false, withNamespace: "test"),
                config: config
            )
            let urls = await withTaskGroup(of: String.self) { group in
                for _ in 0 ..< 8 {
                    group.addTask { database.reference().url }
                }
                return await group.reduce(into: Set<String>()) { $0.insert($1) }
            }
            #expect(urls.count == 1)
        }
    }
}
