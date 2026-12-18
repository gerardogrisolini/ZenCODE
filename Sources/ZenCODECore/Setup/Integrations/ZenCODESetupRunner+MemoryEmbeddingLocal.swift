//
//  ZenCODESetupRunner+MemoryEmbeddingLocal.swift
//  ZenCODE
//
//  The "Use local embeddings" choice of the Memory embeddings menu: the model
//  submenu, the check of what is missing, and the build of llama.cpp and the
//  download of the model, each after one confirmation and only when it is not
//  done yet. The runtime does the work (`LocalEmbeddingServerBuilder`,
//  `LocalEmbeddingModelInstaller`); this file asks, shows the log and the
//  progress, and decides whether `local` may be staged.
//

import Foundation
import ZenCODERuntime

/// How the local-embeddings setup builds llama.cpp, downloads the model and
/// stops the server, with the seams tests use to keep real builds, the network,
/// real processes, the real support folder and the terminal out of it. It is
/// the counterpart of `DS4SetupEngineOptions`.
struct LocalEmbeddingSetupOptions {
    /// Installs `model` in the layout and reports each step; the default runs
    /// the real `LocalEmbeddingModelInstaller`.
    typealias ModelInstaller = @Sendable (
        LocalEmbeddingModel,
        LocalEmbeddingLayout,
        @Sendable (LocalEmbeddingModelInstaller.Step) -> Void
    ) async throws -> Void

    /// Checks the prerequisites and builds `llama-server`. The default runs the
    /// real build script.
    var builder: any LocalEmbeddingServerBuilding
    /// Downloads and verifies the model.
    var installModel: ModelInstaller
    /// The launcher whose `stop()` ends the shared server of a layout.
    var makeLauncher: @Sendable (LocalEmbeddingLayout) -> LocalEmbeddingServerLauncher
    /// Where the build, the models and the server state live (`nil`: the app
    /// support folder).
    var supportDirectory: URL?
    /// Replaces the model submenu: receives its title, its items and the
    /// preselected id, and returns the chosen id (`nil` is Esc).
    var selectModel: ((String, [TerminalCheckboxMenuItem<String>], String) -> String?)?
    /// Replaces the confirmation: receives the question and the help text and
    /// returns the answer (`nil`: asks in the terminal, where Esc throws
    /// `ZenCODESetupError.cancelled`).
    var confirm: ((String, String?) throws -> Bool)?
    /// Receives everything the setup prints about local embeddings, including
    /// the build log and the download progress, as raw text (`nil`: standard
    /// error).
    var write: (@Sendable (String) -> Void)?

    init(
        builder: any LocalEmbeddingServerBuilding = LocalEmbeddingServerBuilder(),
        installModel: @escaping ModelInstaller = { model, layout, progress in
            _ = try await LocalEmbeddingModelInstaller(layout: layout).install(model, progress: progress)
        },
        makeLauncher: @escaping @Sendable (LocalEmbeddingLayout) -> LocalEmbeddingServerLauncher = {
            LocalEmbeddingServerLauncher(layout: $0)
        },
        supportDirectory: URL? = nil,
        selectModel: ((String, [TerminalCheckboxMenuItem<String>], String) -> String?)? = nil,
        confirm: ((String, String?) throws -> Bool)? = nil,
        write: (@Sendable (String) -> Void)? = nil
    ) {
        self.builder = builder
        self.installModel = installModel
        self.makeLauncher = makeLauncher
        self.supportDirectory = supportDirectory
        self.selectModel = selectModel
        self.confirm = confirm
        self.write = write
    }

    var layout: LocalEmbeddingLayout {
        supportDirectory.map { LocalEmbeddingLayout(supportDirectory: $0) } ?? LocalEmbeddingLayout()
    }

    /// The raw-text writer: the injected one, or standard error.
    var rawWriter: @Sendable (String) -> Void {
        write ?? { AgentOutput.standardError.writeString($0) }
    }

    /// One line, with its newline, through ``rawWriter``.
    var lineWriter: @Sendable (String) -> Void {
        let writer = rawWriter
        return { writer($0 + "\n") }
    }
}

extension ZenCODESetupRunner {
    /// Title of the local choice in the Memory embeddings menu.
    static let localEmbeddingChoiceTitle = "Use local embeddings"

    /// Title of the model submenu.
    static let localEmbeddingModelMenuTitle = "Local embedding model"

    // MARK: - Model submenu

    /// Pure submenu construction: every model of the catalog with its download
    /// size and the length of its vectors, and `installed` for the models whose
    /// file is already in `layout`. The default is the configured local model
    /// when the catalog has it, otherwise ``LocalEmbeddingCatalog/defaultModelID``.
    static func localEmbeddingModelMenu(
        existingSettings: AgentMemoryEmbeddingSettingsManifest?,
        layout: LocalEmbeddingLayout
    ) -> (
        items: [TerminalCheckboxMenuItem<String>],
        defaultChoice: String
    ) {
        let items = LocalEmbeddingCatalog.models.map { model in
            TerminalCheckboxMenuItem(
                value: model.id,
                title: model.displayName,
                detail: localEmbeddingModelDetail(model, isInstalled: layout.isModelInstalled(model))
            )
        }
        let defaultChoice = LocalEmbeddingCatalog.model(id: existingSettings?.localModelID)?.id
            ?? LocalEmbeddingCatalog.defaultModelID
        return (items, defaultChoice)
    }

    /// `2.5 GB download · 2560 dimensions · installed`.
    static func localEmbeddingModelDetail(
        _ model: LocalEmbeddingModel,
        isInstalled: Bool
    ) -> String {
        var parts = [
            "\(localEmbeddingByteDescription(model.sizeBytes)) download",
            "\(model.dimensions) dimensions"
        ]
        if isInstalled {
            parts.append("installed")
        }
        return parts.joined(separator: " · ")
    }

    /// `2.5 GB` from a gigabyte on, otherwise whole megabytes (`639 MB`).
    static func localEmbeddingByteDescription(_ bytes: Int64) -> String {
        if bytes >= 1_000_000_000 {
            return String(format: "%.1f GB", Double(bytes) / 1_000_000_000)
        }
        return "\(max(1, Int((Double(bytes) / 1_000_000).rounded()))) MB"
    }

    // MARK: - Selection

    /// The prompts of the local choice: the model submenu, then
    /// ``prepareLocalEmbedding(_:options:)``. Esc on the submenu or on the
    /// confirmation, and every outcome that leaves the files incomplete, throw
    /// `ZenCODESetupError.cancelled`, which sends the operator back to the
    /// Memory embeddings menu with nothing staged.
    static func localEmbeddingSelection(
        existingSettings: AgentMemoryEmbeddingSettingsManifest?,
        options: LocalEmbeddingSetupOptions
    ) async throws -> MemoryEmbeddingSetupSelection {
        let menu = localEmbeddingModelMenu(existingSettings: existingSettings, layout: options.layout)
        let modelID: String
        if let selectModel = options.selectModel {
            guard let chosen = selectModel(localEmbeddingModelMenuTitle, menu.items, menu.defaultChoice) else {
                throw ZenCODESetupError.cancelled
            }
            modelID = chosen
        } else {
            modelID = try promptMenuChoice(
                title: localEmbeddingModelMenuTitle,
                items: menu.items,
                selected: menu.defaultChoice
            )
        }
        guard let model = LocalEmbeddingCatalog.model(id: modelID) else {
            throw ZenCODESetupError.invalidChoice(modelID)
        }
        guard try await prepareLocalEmbedding(model, options: options) else {
            throw ZenCODESetupError.cancelled
        }
        return MemoryEmbeddingSetupSelection(endpoint: nil, localModelID: model.id)
    }

    // MARK: - Preparation

    /// Makes `model` usable on this machine and returns whether `local` may be
    /// staged for it.
    ///
    /// 1. When `llama-server` is not installed, checks git, CMake and the
    ///    compilers. What is missing is written with the commands that install
    ///    it and the result is `false`.
    /// 2. Asks once, with the question and the help of
    ///    ``localEmbeddingConfirmation(model:needsBuild:needsDownload:layout:)``,
    ///    only when something is left to do; Esc throws
    ///    `ZenCODESetupError.cancelled`, "No" writes that nothing was installed
    ///    and returns `false`.
    /// 3. Builds llama.cpp when `llama-server` is not installed, streaming the
    ///    log like the DS4 engine build.
    /// 4. Downloads the model when it is not installed, with at most one
    ///    progress update per percent. An interrupted download is kept and
    ///    resumes the next time.
    ///
    /// A failure is written (with the command that repeats the build by hand,
    /// or the note that the partial download is kept) and returns `false`; it
    /// is never thrown, so it cannot cancel the setup. Only cancellation of the
    /// task propagates.
    static func prepareLocalEmbedding(
        _ model: LocalEmbeddingModel,
        options: LocalEmbeddingSetupOptions
    ) async throws -> Bool {
        let layout = options.layout
        let release = LocalEmbeddingCatalog.llamaCpp
        let request = LocalEmbeddingServerBuildRequest(layout: layout, release: release)
        let rawWrite = options.rawWriter
        let emit = options.lineWriter
        let needsBuild = !layout.isServerBinaryInstalled(for: release)
        let needsDownload = !layout.isModelInstalled(model)

        if needsBuild {
            do {
                try await options.builder.checkPrerequisites(request) { _ in }
            } catch {
                try rethrowIfCancelled(error)
                rawWrite(localEmbeddingBuildFailureText(error, request: request, phase: .prerequisites))
                return false
            }
        }

        if needsBuild || needsDownload {
            let confirmation = localEmbeddingConfirmation(
                model: model,
                needsBuild: needsBuild,
                needsDownload: needsDownload,
                layout: layout
            )
            let confirmed: Bool
            if let confirm = options.confirm {
                confirmed = try confirm(confirmation.question, confirmation.help)
            } else {
                confirmed = try promptYesNo(
                    confirmation.question,
                    defaultValue: true,
                    help: confirmation.help
                )
            }
            guard confirmed else {
                rawWrite("Local embeddings not set up: nothing was installed and nothing was saved.\n\n")
                return false
            }
        }

        if needsBuild {
            try Task.checkCancellation()
            emit("==> Building llama.cpp \(release.tag) (\(release.shortCommit)) for local embeddings")
            do {
                let binary = try await options.builder.build(request, output: emit)
                emit("llama-server built: \(binary.path)")
            } catch {
                try rethrowIfCancelled(error)
                rawWrite(localEmbeddingBuildFailureText(error, request: request, phase: .build))
                return false
            }
        }

        if needsDownload {
            try Task.checkCancellation()
            emit(
                "==> Downloading \(model.displayName) (\(localEmbeddingByteDescription(model.sizeBytes))) from huggingface.co/\(model.repository)"
            )
            let printer = LocalEmbeddingDownloadPrinter(modelName: model.displayName, write: rawWrite)
            do {
                try await options.installModel(model, layout) { step in
                    printer.report(step)
                }
                printer.finish()
            } catch {
                printer.finish()
                try rethrowIfCancelled(error)
                rawWrite(localEmbeddingDownloadFailureText(error, model: model, layout: layout))
                return false
            }
        }

        rawWrite(
            "Local embeddings are ready: \(model.displayName). They are saved when you choose Finish setup.\n\n"
        )
        return true
    }

    /// The question and the help of the confirmation, for the steps that are
    /// left: `Build llama.cpp and download 2.5 GB for local embeddings?`,
    /// `Build llama.cpp for local embeddings?` or
    /// `Download 2.5 GB for local embeddings?`.
    static func localEmbeddingConfirmation(
        model: LocalEmbeddingModel,
        needsBuild: Bool,
        needsDownload: Bool,
        layout: LocalEmbeddingLayout
    ) -> (question: String, help: String) {
        let release = LocalEmbeddingCatalog.llamaCpp
        let size = localEmbeddingByteDescription(model.sizeBytes)
        var actions: [String] = []
        var details: [String] = []
        if needsBuild {
            actions.append("Build llama.cpp")
            details.append(
                "Build: ZenCODE fetches llama.cpp \(release.tag) (\(release.shortCommit)) from \(release.repositoryURL.absoluteString) and compiles llama-server in \(layout.buildDirectory(for: release).path). It needs git, CMake and a C/C++ compiler and can take several minutes."
            )
        }
        if needsDownload {
            actions.append(needsBuild ? "download \(size)" : "Download \(size)")
            details.append(
                "Download: \(model.displayName), \(size), from huggingface.co/\(model.repository) into \(layout.modelDirectory(for: model).path). A download that is interrupted resumes the next time."
            )
        }
        return (
            "\(actions.joined(separator: " and ")) for local embeddings?",
            details.joined(separator: "\n")
        )
    }

    // MARK: - Failures

    /// Rethrows a cancellation of the task: setup is being torn down and must
    /// not go back to a menu. A `CancellationError` that is not a cancelled
    /// task is a failure like any other.
    private static func rethrowIfCancelled(_ error: any Error) throws {
        if Task.isCancelled {
            throw CancellationError()
        }
    }

    private static func localEmbeddingErrorDescription(_ error: any Error) -> String {
        error is CancellationError ? "cancelled" : error.localizedDescription
    }

    /// Where in the llama.cpp preparation a failure happened.
    enum LocalEmbeddingBuildPhase: Sendable, Equatable {
        /// The check of git, CMake and the compilers, before the question: the
        /// build script may not exist yet.
        case prerequisites
        /// The build itself.
        case build
    }

    /// The prerequisites that are missing with the commands that install them,
    /// or the failure with the command that repeats the build by hand (only
    /// for a failure of the build that comes after the script was written).
    static func localEmbeddingBuildFailureText(
        _ error: any Error,
        request: LocalEmbeddingServerBuildRequest,
        phase: LocalEmbeddingBuildPhase
    ) -> String {
        var lines: [String]
        if case let LocalEmbeddingServerBuildError.missingPrerequisites(missing, installCommands) = error {
            lines = ["llama.cpp cannot be built yet. Missing:"]
            lines += missing.map { "  - \($0)" }
            if !installCommands.isEmpty {
                lines.append("Install them with:")
                lines += installCommands.map { "  \($0)" }
            }
            lines.append("Then choose \"\(localEmbeddingChoiceTitle)\" again. Nothing was saved.")
            return lines.joined(separator: "\n") + "\n\n"
        }
        let message = localEmbeddingErrorDescription(error)
        switch phase {
        case .prerequisites:
            lines = ["The prerequisites of the llama.cpp build could not be checked: \(message)"]
        case .build:
            lines = ["llama.cpp build failed: \(message)"]
        }
        // These fail before the script is written or run, so a command that
        // runs it would not exist yet; with a build in progress elsewhere,
        // running it by hand would collide with that build.
        var scriptExists = phase == .build
        if let buildError = error as? LocalEmbeddingServerBuildError {
            switch buildError {
            case .unsupportedPlatform, .invalidJobCount, .preparationFailed, .buildInProgress:
                scriptExists = false
            default:
                break
            }
        }
        if scriptExists {
            let command = LocalEmbeddingServerBuilder.manualCommand(for: request)
            if !message.contains(command) {
                lines.append("Run the build manually with:\n\(command)")
            }
        }
        lines.append("Nothing was saved. Fix the problem, then choose \"\(localEmbeddingChoiceTitle)\" again.")
        return lines.joined(separator: "\n") + "\n\n"
    }

    /// The download failure and what happens next: a partial download that is
    /// still on disk resumes the next time.
    static func localEmbeddingDownloadFailureText(
        _ error: any Error,
        model: LocalEmbeddingModel,
        layout: LocalEmbeddingLayout
    ) -> String {
        var lines = ["Embedding model download failed: \(localEmbeddingErrorDescription(error))"]
        // These two messages already say what to do next.
        var saysWhatNext = false
        if let installError = error as? LocalEmbeddingModelInstallError {
            switch installError {
            case .incompleteDownload, .checksumMismatch:
                saysWhatNext = true
            default:
                break
            }
        }
        if !saysWhatNext {
            let partialURL = layout.modelStagingFileURL(for: model)
            if let size = (try? FileManager.default.attributesOfItem(atPath: partialURL.path))?[.size] as? NSNumber,
               size.int64Value > 0 {
                lines.append(
                    "The partial download (\(localEmbeddingByteDescription(size.int64Value))) is kept and resumes the next time you choose \"\(localEmbeddingChoiceTitle)\"."
                )
            } else {
                lines.append("Choose \"\(localEmbeddingChoiceTitle)\" again to retry.")
            }
        }
        lines.append("Nothing was saved.")
        return lines.joined(separator: "\n") + "\n\n"
    }
}
