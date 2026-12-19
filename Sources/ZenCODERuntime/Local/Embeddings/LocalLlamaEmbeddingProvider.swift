//
//  LocalLlamaEmbeddingProvider.swift
//  ZenCODE
//
//  `EmbeddingProvider` backed by the shared local `llama-server`.
//
//  The first `embed` of a process starts (or reuses) the server through
//  `LocalEmbeddingServerCoordinator`. The start runs in an unstructured task:
//  a caller that gives up — automatic recall waits 10–5000 ms and then falls
//  back to BM25 while the model loads — stops waiting without cancelling the
//  start, so a later recall finds the server ready. A caller can also bound
//  its wait with `LocalLlamaEmbeddingProvider.startupWaitLimit` (the memory
//  tools do), with the same effect.
//
//  Before that first start the process takes its lease on the shared server
//  (`LocalEmbeddingClientLease`) and keeps it until it exits: the server stops
//  when the last process that holds a lease leaves. A process that never
//  embeds locally holds no lease and its exit does nothing.
//

import Foundation
import Synchronization

/// Embeds text with a local catalog model.
package struct LocalLlamaEmbeddingProvider: EmbeddingProvider {
    /// Longest input sent, in UTF-8 bytes.
    ///
    /// `llama-server` does not truncate: with `--pooling last` an input of
    /// `n_ctx` tokens or more fails with HTTP 400 `exceed_context_size_error`.
    /// The client cannot count tokens, but the GGUF tokenizers of the catalog
    /// are byte-level BPE, whose every token covers at least one byte, so an
    /// input of at most `contextTokens - 64` bytes always fits, with room for
    /// the special tokens the server adds. Longer text is cut at a Unicode
    /// scalar boundary: its beginning is what gets embedded.
    package static let maximumInputBytes = LocalEmbeddingServerConfiguration.contextTokens - 64

    private static let transport = RemoteTransportCore()

    /// The longest the current task waits for a start of the shared server
    /// (spawn and model load, or another process holding the server lock)
    /// before `embed` throws ``LocalEmbeddingServerError/startupStillInProgress(waitLimit:)``;
    /// the start goes on, so a later call finds the server ready. `nil`, the
    /// default, waits for the start to end (at most the launcher's startup and
    /// lock timeouts): automatic recall bounds its wait with its own deadline,
    /// and the re-embedding run waits for the start it depends on. A ready
    /// server is never affected: the bound covers the start only, not the
    /// request.
    @TaskLocal package static var startupWaitLimit: Duration?

    package let model: LocalEmbeddingModel
    let coordinator: LocalEmbeddingServerCoordinator
    /// Sends one `/v1/embeddings` request; a seam for tests.
    let request: @Sendable (LocalEmbeddingServerEndpoint, String) async throws -> [Float]

    /// Vector identity: `LocalEmbeddingModel.vectorModelID`, never the
    /// endpoint, whose port changes at every server start.
    package var modelID: String {
        model.vectorModelID
    }

    /// A provider for `model` sharing the process-wide coordinator of `layout`.
    package init(model: LocalEmbeddingModel, layout: LocalEmbeddingLayout) {
        self.init(
            model: model,
            coordinator: LocalEmbeddingServerCoordinator.shared(
                layout: layout,
                configuration: LocalEmbeddingServerConfiguration(model: model)
            ),
            request: Self.openAICompatibleRequest
        )
    }

    init(
        model: LocalEmbeddingModel,
        coordinator: LocalEmbeddingServerCoordinator,
        request: @escaping @Sendable (LocalEmbeddingServerEndpoint, String) async throws -> [Float]
    ) {
        self.model = model
        self.coordinator = coordinator
        self.request = request
    }

    package func embed(_ text: String) async throws -> [Float] {
        let input = Self.truncatedInput(text)
        let waitLimit = Self.startupWaitLimit
        let endpoint = try await coordinator.endpoint(waitLimit: waitLimit)
        do {
            return try await send(input, to: endpoint)
        } catch {
            // One retry, after the server is ensured again: the server may have
            // been stopped or replaced (connection error), or be loading or
            // waking from `--sleep-idle-seconds` (HTTP 503).
            guard Self.isRetryable(error) else {
                throw error
            }
            try Task.checkCancellation()
            coordinator.invalidate(endpoint)
            let retryEndpoint = try await coordinator.endpoint(waitLimit: waitLimit)
            return try await send(input, to: retryEndpoint)
        }
    }

    /// One request to `endpoint`. A key the server refuses (HTTP 401 or 403)
    /// means the cached endpoint is stale, for example because another process
    /// restarted the server with a new key: it is forgotten before the error
    /// is thrown, so the next call verifies the recorded server again, and
    /// replaces it if its key no longer works, instead of failing until this
    /// process exits.
    private func send(_ input: String, to endpoint: LocalEmbeddingServerEndpoint) async throws -> [Float] {
        do {
            return try validated(await request(endpoint, input))
        } catch {
            if Self.isKeyRejection(error) {
                coordinator.invalidate(endpoint)
            }
            throw error
        }
    }

    /// HTTP 401 or 403 from `/v1/embeddings`.
    static func isKeyRejection(_ error: any Error) -> Bool {
        guard let embeddingError = error as? OpenAICompatibleEmbeddingError,
              case let .httpStatus(status, _) = embeddingError else {
            return false
        }
        return status == 401 || status == 403
    }

    private func validated(_ vector: [Float]) throws -> [Float] {
        guard vector.count == model.dimensions else {
            throw LocalEmbeddingServerError.unexpectedDimensions(expected: model.dimensions, actual: vector.count)
        }
        return vector
    }

    /// `text` cut to at most `maximumBytes` UTF-8 bytes at a scalar boundary.
    static func truncatedInput(_ text: String, maximumBytes: Int = maximumInputBytes) -> String {
        guard text.utf8.count > maximumBytes else {
            return text
        }
        var byteCount = 0
        var end = text.unicodeScalars.startIndex
        for index in text.unicodeScalars.indices {
            let width = UTF8.width(text.unicodeScalars[index])
            guard byteCount + width <= maximumBytes else {
                break
            }
            byteCount += width
            end = text.unicodeScalars.index(after: index)
        }
        return String(text.unicodeScalars[..<end])
    }

    /// Connection failures and HTTP 503 are retried once; anything else
    /// (a 4xx, a malformed body, a timeout of the caller) is not.
    static func isRetryable(_ error: any Error) -> Bool {
        if let transportError = error as? RemoteTransportError {
            switch transportError {
            case .connectionFailure, .closed:
                return true
            default:
                return false
            }
        }
        if let embeddingError = error as? OpenAICompatibleEmbeddingError,
           case .httpStatus(503, _) = embeddingError {
            return true
        }
        return false
    }

    /// The live request: the shared OpenAI-compatible client, without a
    /// `model` field (the server serves one model), with the server key.
    static let openAICompatibleRequest: @Sendable (LocalEmbeddingServerEndpoint, String) async throws -> [Float] = { endpoint, input in
        try await OpenAICompatibleEmbeddingProvider(
            endpoint: endpoint.embeddingsURL,
            apiKey: endpoint.apiKey,
            transport: transport
        ).embed(input)
    }
}

/// Process-wide access to the shared server for one configuration and support
/// directory: it caches the ready endpoint, runs at most one start at a time,
/// and waits for a start in a way the caller can abandon without cancelling it.
package final class LocalEmbeddingServerCoordinator: Sendable {
    private struct State {
        var endpoint: LocalEmbeddingServerEndpoint?
        var startup: Task<LocalEmbeddingServerEndpoint, any Error>?
        var lastFailure: (at: ContinuousClock.Instant, cause: String)?
    }

    /// After a failed start, callers get `recentStartupFailure` for this long
    /// instead of starting the server again on every embedding.
    static let defaultFailureBackoff: Duration = .seconds(30)

    private static let registry = Mutex<[String: LocalEmbeddingServerCoordinator]>([:])

    let launcher: LocalEmbeddingServerLauncher
    let configuration: LocalEmbeddingServerConfiguration
    /// Whether the persisted settings still select this configuration.
    let isConfigured: @Sendable () -> Bool
    let failureBackoff: Duration
    /// The lease of this process on the shared server, taken (once) before the
    /// first start. `nil` takes none: tests, and callers that only stop.
    let lease: LocalEmbeddingClientLease?
    private let state = Mutex(State())

    init(
        launcher: LocalEmbeddingServerLauncher,
        configuration: LocalEmbeddingServerConfiguration,
        isConfigured: @escaping @Sendable () -> Bool,
        failureBackoff: Duration = defaultFailureBackoff,
        lease: LocalEmbeddingClientLease? = nil
    ) {
        self.launcher = launcher
        self.configuration = configuration
        self.isConfigured = isConfigured
        self.failureBackoff = failureBackoff
        self.lease = lease
    }

    /// The coordinator of `configuration` in `layout`, shared by every provider
    /// of this process.
    static func shared(
        layout: LocalEmbeddingLayout,
        configuration: LocalEmbeddingServerConfiguration
    ) -> LocalEmbeddingServerCoordinator {
        let key = [layout.runtimeDirectory.path, configuration.model.id, configuration.release.commit]
            .joined(separator: "\n")
        return registry.withLock { coordinators in
            if let coordinator = coordinators[key] {
                return coordinator
            }
            let model = configuration.model
            let settingsURL = layout.supportDirectory
                .appendingPathComponent(AgentSettingsManifestStore.settingsFilename)
                .standardizedFileURL
            let launcher = LocalEmbeddingServerLauncher(layout: layout)
            let coordinator = LocalEmbeddingServerCoordinator(
                launcher: launcher,
                configuration: configuration,
                isConfigured: {
                    (try? AgentSettingsManifestStore.loadRequired(from: settingsURL))?
                        .memoryEmbedding?.localModelID == model.id
                },
                lease: LocalEmbeddingClientLeases.shared.lease(for: launcher)
            )
            coordinators[key] = coordinator
            return coordinator
        }
    }

    /// The endpoint of a ready server: the cached one, or the result of the
    /// start in flight, or of a new start. Cancelling the caller ends its wait
    /// with `CancellationError` and leaves the start running; so does
    /// `waitLimit` when it passes first, with
    /// ``LocalEmbeddingServerError/startupStillInProgress(waitLimit:)``.
    ///
    /// A start first checks that the persisted settings still select this
    /// model: a provider kept by a long-lived memory store after setup changed
    /// or removed the local option never starts, or replaces, a server.
    func endpoint(waitLimit: Duration? = nil) async throws -> LocalEmbeddingServerEndpoint {
        enum Next {
            case ready(LocalEmbeddingServerEndpoint)
            case wait(Task<LocalEmbeddingServerEndpoint, any Error>)
            case fail(LocalEmbeddingServerError)
        }
        let next: Next = state.withLock { state in
            if let endpoint = state.endpoint {
                return .ready(endpoint)
            }
            if let startup = state.startup {
                return .wait(startup)
            }
            if let lastFailure = state.lastFailure,
               launcher.system.now() < lastFailure.at.advanced(by: failureBackoff) {
                return .fail(.recentStartupFailure(cause: lastFailure.cause))
            }
            // Unstructured: not cancelled when the caller is.
            let startup = Task { try await self.runStartup() }
            state.startup = startup
            return .wait(startup)
        }
        switch next {
        case .ready(let endpoint):
            return endpoint
        case .fail(let error):
            throw error
        case .wait(let startup):
            return try await Self.value(of: startup, waitLimit: waitLimit)
        }
    }

    /// Forgets `endpoint` if it is still the cached one, so the next call
    /// ensures the server again.
    func invalidate(_ endpoint: LocalEmbeddingServerEndpoint) {
        state.withLock { state in
            if state.endpoint == endpoint {
                state.endpoint = nil
            }
        }
    }

    private func runStartup() async throws -> LocalEmbeddingServerEndpoint {
        do {
            guard isConfigured() else {
                throw LocalEmbeddingServerError.notConfigured(modelID: configuration.model.id)
            }
            // Admitted before the lease is taken: once the exit of this process
            // releases the lease and stops the server, this start gives up
            // (`stoppedForExit`) instead of starting, or publishing, a server
            // that nobody would stop. Memory only.
            let admission = (lease?.exitFence ?? LocalEmbeddingServerExitFence()).admission()
            // The lease comes first: while another process leaves it holds the
            // lock exclusively and stops the server, and this start must come
            // after that stop, not run into it. Without an installation there
            // is nothing to lease (and `ensureRunning` throws without touching
            // a file); when the lease cannot be had in time the start goes on
            // without it, as before.
            if let lease,
               launcher.layout.isInstalled(model: configuration.model, release: configuration.release) {
                await lease.acquire()
            }
            let endpoint = try await launcher.ensureRunning(configuration, admission: admission)
            try admission.whileCurrent {
                state.withLock { state in
                    state.endpoint = endpoint
                    state.startup = nil
                    state.lastFailure = nil
                }
            }
            return endpoint
        } catch {
            if (error as? LocalEmbeddingServerError) == .stoppedForExit {
                // Nothing to remember: an embedding after the release takes
                // the lease again and starts the server again.
                state.withLock { $0.startup = nil }
                throw error
            }
            let failedAt = launcher.system.now()
            let cause = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            state.withLock { state in
                state.startup = nil
                state.lastFailure = (failedAt, cause)
            }
            throw error
        }
    }

    /// Waits for `task` until it finishes, the waiting task is cancelled, or
    /// `waitLimit` passes, whichever comes first. `task` itself is never
    /// cancelled.
    static func value(
        of task: Task<LocalEmbeddingServerEndpoint, any Error>,
        waitLimit: Duration? = nil
    ) async throws -> LocalEmbeddingServerEndpoint {
        let waiter = LocalEmbeddingStartupWaiter()
        let timer = waitLimit.map { limit in
            Task {
                do {
                    try await Task.sleep(for: limit)
                } catch {
                    return
                }
                waiter.resume(with: .failure(LocalEmbeddingServerError.startupStillInProgress(waitLimit: limit)))
            }
        }
        defer { timer?.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiter.install(continuation)
                Task {
                    waiter.resume(with: await task.result)
                }
            }
        } onCancel: {
            waiter.resume(with: .failure(CancellationError()))
        }
    }
}

/// A continuation resumed exactly once, by the first of the task result and
/// the waiter's cancellation, whichever arrives first, even before the
/// continuation is installed.
private final class LocalEmbeddingStartupWaiter: Sendable {
    private struct State {
        var continuation: CheckedContinuation<LocalEmbeddingServerEndpoint, any Error>?
        var pending: Result<LocalEmbeddingServerEndpoint, any Error>?
        var finished = false
    }

    private let state = Mutex(State())

    func install(_ continuation: CheckedContinuation<LocalEmbeddingServerEndpoint, any Error>) {
        let pending: Result<LocalEmbeddingServerEndpoint, any Error>? = state.withLock { state in
            if let pending = state.pending {
                state.finished = true
                state.pending = nil
                return pending
            }
            state.continuation = continuation
            return nil
        }
        if let pending {
            continuation.resume(with: pending)
        }
    }

    func resume(with result: Result<LocalEmbeddingServerEndpoint, any Error>) {
        let continuation: CheckedContinuation<LocalEmbeddingServerEndpoint, any Error>? = state.withLock { state in
            guard !state.finished else {
                return nil
            }
            if let continuation = state.continuation {
                state.finished = true
                state.continuation = nil
                return continuation
            }
            if state.pending == nil {
                state.pending = result
            }
            return nil
        }
        continuation?.resume(with: result)
    }
}
