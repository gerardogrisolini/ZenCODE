//
//  ZenLiveBridge.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 27/12/26.
//
//  The app's end of the Live bridge. The Core takes the tools of a session
//  from feature executables only: the bridge declares a feature whose
//  executable is a link to the app itself, and runs in the app the calls that
//  process (``ZenLiveFeatureProcess``) sends back over a Unix socket.
//

import Darwin
import Dispatch
import Foundation
import Synchronization
import ZenCODECore

/// A call of a Live session.
struct ZenLiveToolCall: Sendable {
    let tool: ZenLiveTool
    /// The arguments as the model wrote them, a JSON object not checked
    /// against the schema.
    let arguments: Data
}

/// What the model reads about a call.
struct ZenLiveToolResult: Codable, Sendable {
    let text: String
    let isError: Bool
}

/// The feature `live-sessions` and the socket its calls arrive on.
///
/// Only the feature process is served: a child of this process, of the same
/// user, that runs the same executable, and the one the Core runs the feature
/// in now (``attach(to:)``). Any other connection is closed before a byte of it
/// is read. The latest connection of the feature replaces the one before it,
/// which a restarted feature may have left.
///
/// The Core runs a persistent feature in that one process alone, never in one
/// for each call. So no other child is the feature, not even one that a shell
/// command the user allowed turns, with `exec`, into this executable.
final class ZenLiveBridge: Sendable {
    private struct State {
        var connection: ZenLiveBridgeConnection?
        /// `nil` until it is attached: no process is the feature then.
        var featureRuntime: SwiftFeatureRuntime?
        var isClosed = false
    }

    /// Stored, since the Core compares features and each descriptor has an
    /// identity of its own.
    let feature: SwiftFeatureBundle

    private let handler: @Sendable (ZenLiveToolCall) async -> ZenLiveToolResult
    private let folder: ZenLiveBridgeFolder
    private let listener: any DispatchSourceRead
    private let state = Mutex(State())

    /// Starts to listen; it serves nothing before ``attach(to:)``.
    ///
    /// `handler` runs a call, off the main actor. Its task is cancelled when
    /// the feature gives the call up, after
    /// ``ZenLiveBridgeWire/answerTimeout`` at most, and when the bridge closes.
    init(handler: @escaping @Sendable (ZenLiveToolCall) async -> ZenLiveToolResult) throws {
        // The link leads to the path the kernel reports for this process, the
        // one the peer check compares with: it follows a bundle moved while the
        // app runs.
        guard let executablePath = Self.executablePath(of: getpid()), access(executablePath, X_OK) == 0 else {
            throw ZenLiveBridgeError.executableReplaced
        }
        let folder = try ZenLiveBridgeFolder()
        let descriptor: Int32
        do {
            guard symlink(executablePath, folder.linkPath) == 0 else {
                throw ZenLiveBridgeError.systemCall("symlink", errno)
            }
            descriptor = try Self.listen(at: folder.socketPath)
        } catch {
            folder.remove()
            throw error
        }
        self.handler = handler
        self.folder = folder
        feature = SwiftFeatureBundle(
            id: "live-sessions",
            executableURL: URL(fileURLWithPath: folder.linkPath, isDirectory: false),
            tools: ZenLiveTool.allCases.map(\.descriptor),
            supportsPersistentSession: true,
            invocationTimeoutSeconds: ZenLiveBridgeWire.invocationTimeoutSeconds,
            source: .bundled
        )
        let queue = DispatchQueue(label: "ZenCODE.live-bridge")
        let (candidates, candidate) = AsyncStream.makeStream(of: (ZenLiveBridgeConnection, pid_t).self)
        listener = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
        listener.setEventHandler {
            let connected = accept(descriptor, nil, nil)
            guard connected >= 0 else {
                return
            }
            // At once: a process started meanwhile must not inherit it.
            _ = fcntl(connected, F_SETFD, FD_CLOEXEC)
            guard let processID = Self.childProcess(connected, executablePath: executablePath) else {
                Darwin.close(connected)
                return
            }
            if let connection = ZenLiveBridgeConnection(descriptor: connected) {
                candidate.yield((connection, processID))
            }
        }
        listener.setCancelHandler {
            Darwin.close(descriptor)
            candidate.finish()
        }
        listener.activate()
        // Off the queue, which waits for no actor, and one at a time, so they
        // are served in the order they came.
        Task(name: "Live bridge connections") { [weak self] in
            for await (connection, processID) in candidates {
                guard let self, await isFeatureProcess(processID) else {
                    connection.close()
                    continue
                }
                serve(connection)
            }
        }
        queue.async {
            ZenLiveBridgeFolder.removeLeftovers()
        }
    }

    deinit {
        close()
    }

    /// Serves the process in which `featureRuntime` runs ``feature``, whichever
    /// it is at each call: the Core starts it anew when it exited.
    func attach(to featureRuntime: SwiftFeatureRuntime) {
        state.withLock { $0.featureRuntime = featureRuntime }
    }

    /// Asked while the process waits for the answer to its call, which holds
    /// neither of the actors that know it.
    private func isFeatureProcess(_ processID: pid_t) async -> Bool {
        let featureRuntime = state.withLock { $0.featureRuntime }
        return await featureRuntime?.isPersistentProcess(processID, ofFeature: feature.id) == true
    }

    /// Ends the call in progress and removes the folder; the feature is then of
    /// no use. Idempotent.
    func close() {
        let (wasClosed, connection) = state.withLock { state in
            defer { state = State(isClosed: true) }
            return (state.isClosed, state.connection)
        }
        guard !wasClosed else {
            return
        }
        listener.cancel()
        connection?.close()
        folder.remove()
    }

    /// Runs the call `connection` carries.
    private func serve(_ connection: ZenLiveBridgeConnection) {
        let (isClosed, previous) = state.withLock { state in
            defer {
                if !state.isClosed {
                    state.connection = connection
                }
            }
            return (state.isClosed, state.connection)
        }
        previous?.close()
        guard !isClosed else {
            connection.close()
            return
        }
        Task(name: "Live bridge call") { [handler] in
            defer { connection.close() }
            guard let message = try? await connection.receive() else {
                return
            }
            guard let request = try? JSONDecoder().decode(ZenLiveBridgeWire.Request.self, from: message),
                  let arguments = try? JSONEncoder().encode(request.arguments) else {
                // Without an answer the model would read that the action may
                // have been done.
                let refusal = ZenLiveToolResult(
                    text: "The ZenCODE app could not read the request, so nothing was done.",
                    isError: true
                )
                try? await Self.send(refusal, over: connection)
                return
            }
            let call = Task(name: "Live tool call") {
                await handler(ZenLiveToolCall(tool: request.tool, arguments: arguments))
            }
            // The feature sends nothing more: this ends with the connection.
            Task(name: "Live bridge hang-up") {
                _ = try? await connection.receive()
                call.cancel()
            }
            try? await Self.send(await call.value, over: connection)
        }
    }

    private static func send(_ result: ZenLiveToolResult, over connection: ZenLiveBridgeConnection) async throws {
        do {
            try await connection.send(JSONEncoder().encode(result))
        } catch let error as ZenLiveBridgeError {
            guard case .messageTooLong = error else {
                throw error
            }
            let failure = ZenLiveToolResult(text: error.localizedDescription, isError: true)
            try await connection.send(JSONEncoder().encode(failure))
        }
    }

    private static func listen(at path: String) throws -> Int32 {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else {
            throw ZenLiveBridgeError.systemCall("socket", errno)
        }
        do {
            guard try ZenLiveBridgeFolder.withSocketAddress(path, { bind(descriptor, $0, $1) }) == 0 else {
                throw ZenLiveBridgeError.systemCall("bind", errno)
            }
            guard fcntl(descriptor, F_SETFD, FD_CLOEXEC) == 0,
                  fcntl(descriptor, F_SETFL, O_NONBLOCK) == 0,
                  Darwin.listen(descriptor, 8) == 0 else {
                throw ZenLiveBridgeError.systemCall("listen", errno)
            }
        } catch {
            Darwin.close(descriptor)
            throw error
        }
        return descriptor
    }

    /// The process at the other end of the socket `descriptor`, when it is a
    /// child of this process, of the same user, that runs the executable at
    /// `executablePath`.
    private static func childProcess(_ descriptor: Int32, executablePath: String) -> pid_t? {
        var user = uid_t()
        var group = gid_t()
        var processID = pid_t()
        var size = socklen_t(MemoryLayout<pid_t>.size)
        var information = proc_bsdinfo()
        let informationSize = Int32(MemoryLayout<proc_bsdinfo>.size)
        let isChild = getpeereid(descriptor, &user, &group) == 0
            && user == geteuid()
            && getsockopt(descriptor, SOL_LOCAL, LOCAL_PEERPID, &processID, &size) == 0
            && proc_pidinfo(processID, PROC_PIDTBSDINFO, 0, &information, informationSize) == informationSize
            && information.pbi_ppid == UInt32(getpid())
            && Self.executablePath(of: processID) == executablePath
        return isChild ? processID : nil
    }

    /// The path of the executable of a process, with its links resolved.
    private static func executablePath(of processID: pid_t) -> String? {
        var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(processID, &buffer, UInt32(buffer.count))
        return length > 0 ? String(decoding: buffer.prefix(Int(length)), as: UTF8.self) : nil
    }
}
