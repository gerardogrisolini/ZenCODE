//
//  ZenCODESetupRunner+MemoryEmbeddingLocalServer.swift
//  ZenCODE
//
//  What setup does about the shared `llama-server` of local embeddings besides
//  installing it: it stops the server when a saved configuration replaces or
//  removes the local model, around an imported backup that replaces the support
//  directory (holding the server lock until the import is done), and after a
//  reset of the configuration; and it prints the model download progress.
//

import Foundation
import Synchronization
import ZenCODERuntime

extension ZenCODESetupRunner {
    // MARK: - Stop

    /// Whether saving `finalSettings` over `originalSettings` replaces or
    /// removes a local model: a previous `local` that the final settings do not
    /// keep (another model, an endpoint, or BM25 only). Pure.
    static func localEmbeddingServerIsReplaced(
        originalSettings: AgentMemoryEmbeddingSettingsManifest?,
        finalSettings: AgentMemoryEmbeddingSettingsManifest?
    ) -> Bool {
        guard let previousModelID = originalSettings?.localModelID else {
            return false
        }
        return finalSettings?.localModelID != previousModelID
    }

    /// Run after setup saved the settings: stops the shared local embedding
    /// server when the saved configuration replaced or removed the `local` one
    /// that setup started with, so no `llama-server` is left running for a
    /// model that is no longer selected. Returns `true` when a server process
    /// was stopped. It never throws: a failure is written as a warning.
    @discardableResult
    static func stopLocalEmbeddingServerIfReplaced(
        originalSettings: AgentMemoryEmbeddingSettingsManifest?,
        finalSettings: AgentMemoryEmbeddingSettingsManifest?,
        options: LocalEmbeddingSetupOptions = LocalEmbeddingSetupOptions()
    ) async -> Bool {
        guard localEmbeddingServerIsReplaced(
            originalSettings: originalSettings,
            finalSettings: finalSettings
        ) else {
            return false
        }
        return await stopLocalEmbeddingServer(layout: options.layout, options: options)
    }

    /// Line written before a stop that may have to wait: when a server is
    /// recorded, or when another process holds the server lock (it may be
    /// starting the server, which can take minutes).
    static let localEmbeddingServerStoppingLine = "Stopping the local embedding server…\n"

    /// Stops the recorded server of `layout`. A stop that fails is written as a
    /// warning and the caller goes on. Returns `true` when a server process was
    /// stopped.
    @discardableResult
    static func stopLocalEmbeddingServer(
        layout: LocalEmbeddingLayout,
        options: LocalEmbeddingSetupOptions
    ) async -> Bool {
        let write = options.rawWriter
        let launcher = options.makeLauncher(layout)
        let announcer = LocalEmbeddingStopAnnouncer(write: write)
        if launcher.recordedState() != nil {
            announcer.announce()
        }
        do {
            let stopped = try await launcher.stop(onLockWait: announcer.announce)
            if stopped {
                write("Stopped the local embedding server.\n")
            }
            return stopped
        } catch {
            write(
                "Warning: the local embedding server could not be stopped: \(error.localizedDescription)\n"
            )
            return false
        }
    }

    // MARK: - Backup import

    /// Imports `archiveURL` into `supportDirectoryURL` with the local embedding
    /// server recorded there stopped, and with its lock held until the import
    /// is done: the import replaces every file of the support directory, state
    /// file included, so a server left running, or started meanwhile by
    /// another process (ZenApp recalling memory), would be orphaned, with
    /// nothing that can stop it. A process that waited for the lock finds the
    /// files of the imported directory (where `embeddings/` is not installed)
    /// and starts nothing. A failure to stop, or to take the lock, is a warning
    /// and the import goes on. `performImport` replaces the real import in
    /// tests.
    static func importBackupStoppingLocalEmbeddingServer(
        from archiveURL: URL,
        into supportDirectoryURL: URL,
        fileManager: FileManager = .default,
        localEmbeddings: LocalEmbeddingSetupOptions = LocalEmbeddingSetupOptions(),
        performImport: (URL, URL, FileManager) throws -> SupportDirectoryArchive.ImportResult = {
            try SupportDirectoryArchive.import(from: $0, into: $1, fileManager: $2)
        }
    ) async throws -> SupportDirectoryArchive.ImportResult {
        let write = localEmbeddings.rawWriter
        let launcher = localEmbeddings.makeLauncher(LocalEmbeddingLayout(supportDirectory: supportDirectoryURL))
        let announcer = LocalEmbeddingStopAnnouncer(write: write)
        if launcher.recordedState() != nil {
            announcer.announce()
        }
        return try await launcher.withServerStopped(onLockWait: announcer.announce) { outcome in
            switch outcome {
            case .stopped(true):
                write("Stopped the local embedding server.\n")
            case .stopped(false):
                break
            case let .failed(error):
                write(
                    "Warning: the local embedding server could not be stopped: \(error.localizedDescription)\n"
                )
            }
            return try performImport(archiveURL, supportDirectoryURL, fileManager)
        }
    }

    // MARK: - Reset

    /// Resets the remote configuration, then stops the local embedding server
    /// of the support directory: the reset removes the settings that name the
    /// local model, so a server left running would be orphaned, with nothing
    /// that selects it any more. The stop comes after the reset, so no process
    /// can start the server again in between: a start first checks that the
    /// settings still select the model, and the stop reads the server's state
    /// file, which the reset leaves alone. The stop runs even when the reset
    /// fails (a server that is still configured starts again when needed); a
    /// failure to stop is a warning, and a reset that fails propagates.
    /// `resetConfiguration` replaces the real reset in tests.
    static func resetRemoteConfigurationStoppingLocalEmbeddingServer(
        localEmbeddings: LocalEmbeddingSetupOptions = LocalEmbeddingSetupOptions(),
        resetConfiguration: () throws -> Void = { try resetRemoteConfiguration() }
    ) async throws {
        let resetResult = Result { try resetConfiguration() }
        await stopLocalEmbeddingServer(layout: localEmbeddings.layout, options: localEmbeddings)
        try resetResult.get()
    }
}

/// Writes ``ZenCODESetupRunner/localEmbeddingServerStoppingLine`` at most once.
private final class LocalEmbeddingStopAnnouncer: Sendable {
    private let write: @Sendable (String) -> Void
    private let announced = Mutex(false)

    init(write: @escaping @Sendable (String) -> Void) {
        self.write = write
    }

    func announce() {
        let first = announced.withLock { announced in
            defer { announced = true }
            return !announced
        }
        if first {
            write(ZenCODESetupRunner.localEmbeddingServerStoppingLine)
        }
    }
}

/// Prints the download progress of a local embedding model on one line that is
/// rewritten in place, at most once per percent, so a multi-gigabyte download
/// writes about a hundred updates and not one per chunk.
final class LocalEmbeddingDownloadPrinter: Sendable {
    private struct State {
        var lastPercent = -1
        var lineOpen = false
    }

    private let modelName: String
    private let write: @Sendable (String) -> Void
    private let state = Mutex(State())

    init(modelName: String, write: @escaping @Sendable (String) -> Void) {
        self.modelName = modelName
        self.write = write
    }

    func report(_ step: LocalEmbeddingModelInstaller.Step) {
        let output: String? = state.withLock { state in
            switch step {
            case let .checkingPartialDownload(bytes):
                let prefix = state.lineOpen ? "\n" : ""
                state.lineOpen = false
                return "\(prefix)  Checking the \(ZenCODESetupRunner.localEmbeddingByteDescription(bytes)) already downloaded...\n"
            case let .downloading(receivedBytes, totalBytes):
                let percent = totalBytes > 0
                    ? Int(min(receivedBytes, totalBytes) * 100 / totalBytes)
                    : 100
                guard percent != state.lastPercent else {
                    return nil
                }
                state.lastPercent = percent
                state.lineOpen = true
                let received = ZenCODESetupRunner.localEmbeddingByteDescription(receivedBytes)
                let total = ZenCODESetupRunner.localEmbeddingByteDescription(totalBytes)
                return "\r  Downloading \(modelName): \(percent)% (\(received) of \(total))"
            case let .installed(url):
                let prefix = state.lineOpen ? "\n" : ""
                state.lineOpen = false
                state.lastPercent = -1
                return "\(prefix)  Installed \(modelName): \(url.path)\n"
            }
        }
        if let output {
            write(output)
        }
    }

    /// Ends the line that is being rewritten, if any.
    func finish() {
        let lineOpen = state.withLock { state in
            defer { state.lineOpen = false }
            return state.lineOpen
        }
        if lineOpen {
            write("\n")
        }
    }
}
