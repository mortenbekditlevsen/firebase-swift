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

import FirebaseDatabase
import Foundation
import Synchronization

/// Upstream's URLSession WebSocket as in firebase-ios-sdk 11.2.0–11.8.0
/// (`FWebSocketConnection.m`), the versions of #14188, #13877 and #13855,
/// with every callback the task makes reported to the log.
///
/// What it does as upstream did:
/// - A session per connection, its delegate the connection, never
///   invalidated.
/// - `receive` is called right after `resume`, and again after each message.
///   An error before `close()` ends the connection; after it, upstream calls
///   `receive` again, until `didClose` drops the task.
/// - Send errors are only logged: they don't end the connection.
/// - No `didCompleteWithError`: it's implemented here only to report it.
/// - `close()` cancels with a normal closure.
///
/// Turn the Database's connection checks off as well (the probe's "Checks"
/// switch) to replay upstream, which had none.
struct UpstreamReplayTransport: DatabaseTransport {
    let tracker: ReplayTracker

    func withConnection<Result>(
        to request: DatabaseTransportRequest,
        isolation: isolated (any Actor)? = #isolation,
        _ body: (Connection) async throws -> sending Result
    ) async throws -> sending Result {
        var urlRequest = URLRequest(url: request.url)
        for (name, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: name)
        }
        let socket = ReplaySocket(number: tracker.nextNumber(), report: tracker.report)
        // Upstream: a session per connection with the connection as its
        // delegate, never invalidated (so it's kept, with its delegate).
        let session = URLSession(configuration: .default, delegate: socket, delegateQueue: nil)
        socket.start(session.webSocketTask(with: urlRequest))
        tracker.current = socket
        defer { socket.close() }
        try await withTaskCancellationHandler {
            try await socket.waitForOpen()
        } onCancel: {
            socket.close()
        }
        return try await body(Connection(socket: socket))
    }

    struct Connection: DatabaseTransportConnection {
        let socket: ReplaySocket

        var inbound: AsyncThrowingStream<DatabaseFrame, any Error> { socket.inbound }

        /// Upstream sends without waiting, and only logs a failure.
        func send(_ frame: DatabaseFrame) async throws {
            socket.send(frame.string)
        }
    }
}

/// The connections' numbers, the one in use (for the task's state on a
/// return to the foreground), and where reports go.
final class ReplayTracker: Sendable {
    let report: @Sendable (String) -> Void
    private let state = Mutex<(count: Int, current: ReplaySocket?)>((0, nil))

    init(report: @escaping @Sendable (String) -> Void) {
        self.report = report
    }

    func nextNumber() -> Int {
        state.withLock { state in
            state.count += 1
            return state.count
        }
    }

    var current: ReplaySocket? {
        get { state.withLock { $0.current } }
        set { state.withLock { $0.current = newValue } }
    }

    /// The current task's state, e.g. "#3 running, close code 0".
    var snapshot: String {
        current?.snapshot ?? "no connection"
    }
}

/// One connection: `FWebSocketConnection` with an `NSURLSessionWebSocketTask`.
final class ReplaySocket: NSObject, URLSessionWebSocketDelegate, Sendable {
    private struct State {
        /// Upstream's `webSocketTask`: nil once `didClose` arrived.
        var task: URLSessionWebSocketTask?
        /// Kept for the snapshots after `didClose` drops `task`.
        var lastTask: URLSessionWebSocketTask?
        var isClosed = false
        var everConnected = false
        var open: CheckedContinuation<Void, any Error>?
        var openFailure: (any Error)?
        var receiveErrorsAfterClose = 0
    }

    let number: Int
    let inbound: AsyncThrowingStream<DatabaseFrame, any Error>
    private let continuation: AsyncThrowingStream<DatabaseFrame, any Error>.Continuation
    private let report: @Sendable (String) -> Void
    private let state = Mutex(State())

    init(number: Int, report: @escaping @Sendable (String) -> Void) {
        self.number = number
        self.report = report
        (inbound, continuation) = AsyncThrowingStream.makeStream()
    }

    private func log(_ message: String) {
        report("#\(number) \(message)")
    }

    var snapshot: String {
        let (task, closed, errors) = state.withLock { ($0.task ?? $0.lastTask, $0.isClosed, $0.receiveErrorsAfterClose) }
        guard let task else { return "#\(number) no task" }
        let stateName = switch task.state {
        case .running: "running"
        case .suspended: "suspended"
        case .canceling: "canceling"
        case .completed: "completed"
        @unknown default: "state \(task.state.rawValue)"
        }
        var parts = ["#\(number) \(stateName)", "close code \(task.closeCode.rawValue)"]
        if closed { parts.append("closed") }
        if let error = task.error { parts.append("error: \(error.localizedDescription)") }
        if errors > 0 { parts.append("\(errors) receive errors after close") }
        return parts.joined(separator: ", ")
    }

    // MARK: open, close

    /// Upstream's `open`: resume, then ask for data at once.
    func start(_ task: URLSessionWebSocketTask) {
        state.withLock {
            $0.task = task
            $0.lastTask = task
        }
        log("opening")
        task.resume()
        receive()
    }

    func waitForOpen() async throws {
        try await withCheckedThrowingContinuation { continuation in
            let outcome: Result<Void, any Error>? = state.withLock { state in
                if state.everConnected { return .success(()) }
                if let failure = state.openFailure { return .failure(failure) }
                state.open = continuation
                return nil
            }
            if let outcome {
                continuation.resume(with: outcome)
            }
        }
    }

    private func resumeOpen(_ result: Result<Void, any Error>) {
        state.withLock { state in
            if case .failure(let error) = result { state.openFailure = error }
            let continuation = state.open
            state.open = nil
            return continuation
        }?.resume(with: result)
    }

    /// Upstream's `close`: a flag, and a normal closure.
    func close() {
        let task = state.withLock { state -> URLSessionWebSocketTask? in
            guard !state.isClosed else { return nil }
            state.isClosed = true
            return state.task
        }
        guard let task else { return }
        log("closing (client)")
        task.cancel(with: .normalClosure, reason: nil)
        continuation.finish()
        resumeOpen(.failure(CancellationError()))
    }

    /// Upstream's `shutdown`: tells the connection it's over.
    private func shutdown(_ error: (any Error)?) {
        state.withLock { $0.isClosed = true }
        if let error {
            continuation.finish(throwing: error)
        } else {
            continuation.finish()
        }
        resumeOpen(.failure(error ?? URLError(.networkConnectionLost)))
    }

    // MARK: receive, send

    /// Upstream's `receiveWebSocketData`.
    private func receive() {
        guard let task = state.withLock({ $0.task }) else { return }
        task.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(.string(let string)):
                continuation.yield(DatabaseFrame(string))
            case .success:
                break
            case .failure(let error):
                let closed = state.withLock { state in
                    if state.isClosed { state.receiveErrorsAfterClose += 1 }
                    return state.isClosed
                }
                if !closed {
                    log("receive failed, shutting down: \(Self.describe(error))")
                    shutdown(error)
                    return
                }
                // Upstream asks again; didClose ends it by dropping the task.
                if state.withLock({ $0.receiveErrorsAfterClose }) == 1 {
                    log("receive failed after close: \(Self.describe(error))")
                }
            }
            receive()
        }
    }

    func send(_ string: String) {
        guard let task = state.withLock({ $0.task }) else {
            log("send without a task (dropped)")
            return
        }
        task.send(.string(string)) { [weak self] error in
            if let error {
                self?.log("send failed (ignored, as upstream): \(Self.describe(error))")
            }
        }
    }

    // MARK: URLSessionWebSocketDelegate

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                    didOpenWithProtocol protocol: String?) {
        log("didOpen")
        state.withLock { $0.everConnected = true }
        resumeOpen(.success(()))
    }

    /// Upstream's `onClosed`: shuts down unless closed already, and drops the
    /// task.
    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                    didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        let wasClosed = state.withLock { state in
            state.task = nil
            return state.isClosed
        }
        log("didClose \(closeCode.rawValue)\(wasClosed ? "" : "; shutting down")")
        if !wasClosed {
            shutdown(nil)
        }
    }

    /// Not in upstream: reported only, to see whether the task said more
    /// than upstream listened to.
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        log("didComplete (not handled upstream): \(error.map(Self.describe) ?? "no error")")
    }

    private static func describe(_ error: any Error) -> String {
        let error = error as NSError
        return "\(error.domain) \(error.code) \(error.localizedDescription)"
    }
}
