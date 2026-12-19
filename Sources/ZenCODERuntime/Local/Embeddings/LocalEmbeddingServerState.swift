//
//  LocalEmbeddingServerState.swift
//  ZenCODE
//
//  The state file, endpoint and errors of the shared local `llama-server`.
//

import Foundation

/// Where a running local embedding server answers, and the key it requires.
/// The key never appears in the description.
package struct LocalEmbeddingServerEndpoint: Equatable, Sendable, CustomStringConvertible {
    /// Loopback TCP port of the server.
    package let port: Int
    /// Bearer key the server was started with (`--api-key-file`).
    package let apiKey: String

    package init(port: Int, apiKey: String) {
        self.port = port
        self.apiKey = apiKey
    }

    /// `http://127.0.0.1:<port>`
    package var baseURL: URL {
        URL(string: "http://127.0.0.1:\(port)")!
    }

    /// `http://127.0.0.1:<port>/v1/embeddings`
    package var embeddingsURL: URL {
        URL(string: "http://127.0.0.1:\(port)/v1/embeddings")!
    }

    /// `http://127.0.0.1:<port>/v1/models`
    package var modelsURL: URL {
        URL(string: "http://127.0.0.1:\(port)/v1/models")!
    }

    package var description: String {
        "LocalEmbeddingServerEndpoint(port: \(port))"
    }
}

/// What `<runtime>/server.json` records about the server a ZenCODE process
/// started. Written atomically with mode 0600 right after the spawn, under the
/// server lock, and removed when the server is stopped.
package struct LocalEmbeddingServerState: Codable, Equatable, Sendable {
    package static let currentVersion = 1

    package let version: Int
    /// Process id of `llama-server`.
    package let pid: Int32
    /// Loopback port it listens on.
    package let port: Int
    /// llama.cpp release tag of the binary.
    package let llamaCppTag: String
    /// llama.cpp commit of the binary.
    package let llamaCppCommit: String
    /// Absolute path of the binary that was started.
    package let serverBinaryPath: String
    /// Catalog id of the model.
    package let modelID: String
    /// Vector identity of the model (`LocalEmbeddingModel.vectorModelID`).
    package let vectorModelID: String
    /// Absolute path of the GGUF file, as passed to `-m` and reported by
    /// `GET /v1/models` as the model id.
    package let modelPath: String
    /// When the server was started.
    package let startedAt: Date

    package init(
        pid: Int32,
        port: Int,
        llamaCppTag: String,
        llamaCppCommit: String,
        serverBinaryPath: String,
        modelID: String,
        vectorModelID: String,
        modelPath: String,
        startedAt: Date
    ) {
        self.version = Self.currentVersion
        self.pid = pid
        self.port = port
        self.llamaCppTag = llamaCppTag
        self.llamaCppCommit = llamaCppCommit
        self.serverBinaryPath = serverBinaryPath
        self.modelID = modelID
        self.vectorModelID = vectorModelID
        self.modelPath = modelPath
        self.startedAt = startedAt
    }
}

/// Why the local embedding server is not available.
package enum LocalEmbeddingServerError: Error, Equatable, Sendable, LocalizedError {
    /// The `llama-server` binary or the model file is missing.
    case notInstalled(modelID: String)
    /// The persisted settings no longer select this local model.
    case notConfigured(modelID: String)
    /// A path of the layout is a symbolic link or not of the expected kind.
    case unsafePath(String)
    /// The server lock could not be opened or taken.
    case lockFailed(code: Int32)
    /// Another process held the server lock for too long.
    case lockTimedOut
    /// No loopback port could be reserved.
    case portUnavailable(String)
    /// The server could not be started.
    case spawnFailed(String)
    /// The server exited before it was ready; `logTail` ends its log.
    case exitedDuringStartup(logTail: String)
    /// The server did not become ready in time and was stopped; `logTail`
    /// ends its log.
    case startupTimedOut(logTail: String)
    /// Something answered on the port, but not the expected server and model.
    case unexpectedServer
    /// A recent start failed; it is retried after a short pause. `cause`
    /// describes that failure.
    case recentStartupFailure(cause: String)
    /// The caller stopped waiting for a start that is still in progress after
    /// `waitLimit`; the start goes on (see `LocalLlamaEmbeddingProvider.startupWaitLimit`).
    case startupStillInProgress(waitLimit: Duration)
    /// This start was invalidated by last-client shutdown, not a startup failure.
    case stoppedForExit
    /// The server returned a vector of the wrong length.
    case unexpectedDimensions(expected: Int, actual: Int)

    /// Whether this error means that the server could not be made ready (it is
    /// missing, could not be started, or is still starting), so that every
    /// further request would fail the same way, as opposed to a failure of one
    /// request.
    package var isServerUnavailable: Bool {
        switch self {
        case .unexpectedDimensions:
            return false
        case .notInstalled, .notConfigured, .unsafePath, .lockFailed, .lockTimedOut,
             .portUnavailable, .spawnFailed, .exitedDuringStartup, .startupTimedOut,
             .unexpectedServer, .recentStartupFailure, .startupStillInProgress, .stoppedForExit:
            return true
        }
    }

    package var errorDescription: String? {
        switch self {
        case let .notInstalled(modelID):
            return "The local embedding server or the model \(modelID) is not installed. Run zen --setup to install it."
        case let .notConfigured(modelID):
            return "The local embedding model \(modelID) is no longer selected in the settings."
        case let .unsafePath(path):
            return "Refusing to use \(path): it is not a regular directory or file."
        case let .lockFailed(code):
            return "The local embedding server lock could not be taken (errno \(code))."
        case .lockTimedOut:
            return "Timed out waiting for another ZenCODE process to start or stop the local embedding server."
        case let .portUnavailable(reason):
            return "No loopback port is available for the local embedding server: \(reason)."
        case let .spawnFailed(reason):
            return "The local embedding server could not be started: \(reason)."
        case let .exitedDuringStartup(logTail):
            return "The local embedding server exited while starting." + Self.logTailSuffix(logTail)
        case let .startupTimedOut(logTail):
            return "The local embedding server did not become ready in time and was stopped."
                + Self.logTailSuffix(logTail)
        case .unexpectedServer:
            return "The local embedding server port answered with an unexpected server or model."
        case let .recentStartupFailure(cause):
            let cause = cause.trimmingCharacters(in: .whitespacesAndNewlines)
            return "The local embedding server failed to start recently; it will be retried shortly."
                + (cause.isEmpty ? "" : " \(cause)")
        case let .startupStillInProgress(waitLimit):
            return "The local embedding server is still starting after \(waitLimit.components.seconds) seconds; the start goes on in the background."
        case .stoppedForExit:
            return "The local embedding server startup was interrupted because the last client is exiting."
        case let .unexpectedDimensions(expected, actual):
            return "The local embedding server returned \(actual) dimensions instead of \(expected)."
        }
    }

    private static func logTailSuffix(_ logTail: String) -> String {
        let tail = logTail.trimmingCharacters(in: .whitespacesAndNewlines)
        return tail.isEmpty ? "" : " Last lines of its log:\n\(tail)"
    }
}

/// Reads and writes the runtime files of the server. Every write is atomic
/// with mode 0600 in a 0700 directory (`SensitiveFilePermissions`).
enum LocalEmbeddingServerFiles {
    static func readState(_ layout: LocalEmbeddingLayout) -> LocalEmbeddingServerState? {
        guard let data = readPrivateFile(layout.stateFileURL) else {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let state = try? decoder.decode(LocalEmbeddingServerState.self, from: data),
              state.version == LocalEmbeddingServerState.currentVersion else {
            return nil
        }
        return state
    }

    static func writeState(_ state: LocalEmbeddingServerState, _ layout: LocalEmbeddingLayout) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        try SensitiveFilePermissions.write(try encoder.encode(state), to: layout.stateFileURL)
    }

    static func removeState(_ layout: LocalEmbeddingLayout) {
        try? FileManager.default.removeItem(at: layout.stateFileURL)
    }

    /// The key of the running server: the first line of the key file.
    static func readAPIKey(_ layout: LocalEmbeddingLayout) -> String? {
        guard let data = readPrivateFile(layout.apiKeyFileURL) else {
            return nil
        }
        let key = String(decoding: data, as: UTF8.self)
            .split(whereSeparator: \.isNewline)
            .first
            .map(String.init)?
            .trimmingCharacters(in: .whitespaces)
        return key?.isEmpty == false ? key : nil
    }

    /// Writes `key` as the single line `llama-server` reads with `--api-key-file`.
    static func writeAPIKey(_ key: String, _ layout: LocalEmbeddingLayout) throws {
        try SensitiveFilePermissions.write(Data("\(key)\n".utf8), to: layout.apiKeyFileURL)
    }

    /// The last `limit` lines of the server log, for startup errors.
    static func logTail(_ layout: LocalEmbeddingLayout, limit: Int = 12) -> String {
        guard let data = try? Data(contentsOf: layout.logFileURL) else {
            return ""
        }
        let lines = String(decoding: data.suffix(16 * 1_024), as: UTF8.self)
            .split(separator: "\n", omittingEmptySubsequences: false)
        return lines.suffix(limit).joined(separator: "\n")
    }

    /// Restricts an existing private file to 0600 (refusing links) and reads it.
    private static func readPrivateFile(_ url: URL) -> Data? {
        guard (try? SensitiveFilePermissions.hardenExistingFile(at: url)) != nil else {
            return nil
        }
        return try? Data(contentsOf: url)
    }
}
