//
//  LocalEmbeddingLayout.swift
//  ZenCODE
//
//  Where the local embedding files live, under `<support>/embeddings` (0700):
//
//      embeddings/
//        llama.cpp/
//          build.lock                       flock serializing builds (0600)
//          scripts/build-llama-embedding-server.sh   embedded build script, written by setup
//          source/                          git checkout of the llama.cpp sources
//          builds/<tag>-<commit12>/         install prefix of one build
//            bin/llama-server               the server binary
//        models/<repository>/<revision>/<file>.gguf
//          .<file>.gguf.partial             download in progress, kept to resume it
//        runtime/                           shared by every zen/ZenApp process
//          server.json                      state of the running server (0600)
//          server.lock                      flock serializing start and stop (0600)
//          clients.lock                     shared flock of every process that uses the server (0600)
//          api-key                          random key of the running server (0600)
//          server.log                       stdout and stderr of the server (0600)
//          config/                          empty XDG_CONFIG_HOME of the server
//
//  A build of another llama.cpp commit, or a model of another revision, lands
//  in a different directory, so an installation is never silently reused for a
//  different pin. Everything here can be rebuilt or downloaded again from
//  setup, so the support directory backup leaves `embeddings/` out.
//
//  No path below the support directory may be a symbolic link: a link is
//  refused when a directory is created (`createPrivateDirectory`) and makes the
//  files count as not installed (`isInstalled`), so memory uses BM25 instead of
//  failing at every start.
//

import Foundation

/// The file layout of local embeddings for one support directory.
package struct LocalEmbeddingLayout: Equatable, Sendable {
    /// Name of ``rootDirectory`` inside the support directory.
    package static let directoryName = "embeddings"

    /// The ZenCODE support directory (`~/.zencode` or `ZENCODE_SUPPORT_DIRECTORY`).
    package let supportDirectory: URL

    package init(supportDirectory: URL = AppStorageDirectory.appSupportDirectoryURL()) {
        self.supportDirectory = supportDirectory.standardizedFileURL
    }

    // MARK: Directories

    /// `<support>/embeddings`
    package var rootDirectory: URL {
        supportDirectory.appendingPathComponent(Self.directoryName, isDirectory: true)
    }

    /// `<support>/embeddings/llama.cpp`
    package var llamaCppDirectory: URL {
        rootDirectory.appendingPathComponent("llama.cpp", isDirectory: true)
    }

    /// `<support>/embeddings/llama.cpp/scripts`: the private (0700) directory
    /// setup writes the embedded build script into before running it.
    package var scriptsDirectory: URL {
        llamaCppDirectory.appendingPathComponent("scripts", isDirectory: true)
    }

    /// `<support>/embeddings/llama.cpp/build.lock`: the `flock` that keeps two
    /// setups from building (and deleting) the same checkout and build at once.
    package var buildLockFileURL: URL {
        llamaCppDirectory.appendingPathComponent("build.lock", isDirectory: false)
    }

    /// `<scripts directory>/build-llama-embedding-server.sh`
    package var buildScriptURL: URL {
        scriptsDirectory.appendingPathComponent(LocalEmbeddingBuildScript.fileName, isDirectory: false)
    }

    /// `<support>/embeddings/llama.cpp/source`: the git checkout the build
    /// script fetches the pinned commit into.
    package var sourceDirectory: URL {
        llamaCppDirectory.appendingPathComponent("source", isDirectory: true)
    }

    /// `<support>/embeddings/llama.cpp/builds`
    package var buildsDirectory: URL {
        llamaCppDirectory.appendingPathComponent("builds", isDirectory: true)
    }

    /// `<support>/embeddings/llama.cpp/builds/<tag>-<commit12>`: the install
    /// prefix of the build of `release`.
    package func buildDirectory(for release: LlamaCppRelease = LocalEmbeddingCatalog.llamaCpp) -> URL {
        buildsDirectory.appendingPathComponent(release.buildName, isDirectory: true)
    }

    /// `<build directory>/bin/llama-server`
    package func serverBinaryURL(for release: LlamaCppRelease = LocalEmbeddingCatalog.llamaCpp) -> URL {
        buildDirectory(for: release)
            .appendingPathComponent("bin", isDirectory: true)
            .appendingPathComponent("llama-server", isDirectory: false)
    }

    /// `<support>/embeddings/models`
    package var modelsDirectory: URL {
        rootDirectory.appendingPathComponent("models", isDirectory: true)
    }

    /// `<support>/embeddings/models/<repository>/<revision>`
    package func modelDirectory(for model: LocalEmbeddingModel) -> URL {
        var directory = modelsDirectory
        for component in model.repository.split(separator: "/") {
            directory.appendPathComponent(String(component), isDirectory: true)
        }
        return directory.appendingPathComponent(model.revision, isDirectory: true)
    }

    /// The installed GGUF file of `model`.
    package func modelFileURL(for model: LocalEmbeddingModel) -> URL {
        modelDirectory(for: model).appendingPathComponent(model.fileName, isDirectory: false)
    }

    /// Where a download of `model` is written before it is verified and moved
    /// to ``modelFileURL(for:)``, in the same directory so the move is a rename.
    package func modelStagingFileURL(for model: LocalEmbeddingModel) -> URL {
        modelDirectory(for: model).appendingPathComponent(".\(model.fileName).partial", isDirectory: false)
    }

    /// `<support>/embeddings/runtime`
    package var runtimeDirectory: URL {
        rootDirectory.appendingPathComponent("runtime", isDirectory: true)
    }

    /// State of the running server (``LocalEmbeddingServerState``).
    package var stateFileURL: URL {
        runtimeDirectory.appendingPathComponent("server.json", isDirectory: false)
    }

    /// Lock file serializing every start and stop across processes.
    package var lockFileURL: URL {
        runtimeDirectory.appendingPathComponent("server.lock", isDirectory: false)
    }

    /// Lock file of the lease of every process that uses the server
    /// (``LocalEmbeddingClientLease``): each holds a shared `flock` on it until
    /// it exits, and the process that gets it exclusively at its exit is the
    /// last client and stops the server.
    package var clientsLockFileURL: URL {
        runtimeDirectory.appendingPathComponent("clients.lock", isDirectory: false)
    }

    /// API key of the running server, passed with `--api-key-file`.
    package var apiKeyFileURL: URL {
        runtimeDirectory.appendingPathComponent("api-key", isDirectory: false)
    }

    /// Standard output and error of the server.
    package var logFileURL: URL {
        runtimeDirectory.appendingPathComponent("server.log", isDirectory: false)
    }

    /// Empty directory used as the server's `XDG_CONFIG_HOME`, so a user-level
    /// `~/.config/llama.cpp/config.ini` cannot change its options.
    package var serverConfigDirectory: URL {
        runtimeDirectory.appendingPathComponent("config", isDirectory: true)
    }

    // MARK: Installation

    /// `true` when the `llama-server` of `release` exists as an executable
    /// regular file reached without any symbolic link below the support
    /// directory.
    package func isServerBinaryInstalled(for release: LlamaCppRelease = LocalEmbeddingCatalog.llamaCpp) -> Bool {
        let url = serverBinaryURL(for: release)
        return Self.fileType(at: url) == .typeRegular
            && FileManager.default.isExecutableFile(atPath: url.path)
            && hasNoSymbolicLink(below: supportDirectory, to: url)
    }

    /// `true` when the GGUF file of `model` exists as a regular file of the
    /// catalog size, reached without any symbolic link below the support
    /// directory. The SHA-256 is verified by the download before the file is
    /// moved into place, not here: this check runs whenever a memory store opens.
    package func isModelInstalled(_ model: LocalEmbeddingModel) -> Bool {
        let url = modelFileURL(for: model)
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == FileAttributeType.typeRegular,
              let size = (attributes[.size] as? NSNumber)?.int64Value else {
            return false
        }
        return size == model.sizeBytes && hasNoSymbolicLink(below: supportDirectory, to: url)
    }

    /// `true` when both the server of `release` and `model` are installed.
    package func isInstalled(
        model: LocalEmbeddingModel,
        release: LlamaCppRelease = LocalEmbeddingCatalog.llamaCpp
    ) -> Bool {
        isServerBinaryInstalled(for: release) && isModelInstalled(model)
    }

    /// The type of the item at `url` itself (a symbolic link is not followed).
    private static func fileType(at url: URL) -> FileAttributeType? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType
    }

    /// `true` when `url` lies below `base` and none of the components between
    /// them, `url` included, is a symbolic link (or missing). `base` itself may
    /// be a link: the support directory is the user's choice.
    private func hasNoSymbolicLink(below base: URL, to url: URL) -> Bool {
        let baseComponents = base.pathComponents
        let components = url.pathComponents
        guard components.count > baseComponents.count,
              components.starts(with: baseComponents) else {
            return false
        }
        var current = base
        for component in components.dropFirst(baseComponents.count) {
            current.appendPathComponent(component)
            guard let type = Self.fileType(at: current), type != .typeSymbolicLink else {
                return false
            }
        }
        return true
    }

    // MARK: Directory creation

    /// Creates the embeddings root, `llama.cpp`, `models` and `runtime`
    /// directories with mode 0700, and restricts existing ones to 0700.
    package func createDirectories(fileManager: FileManager = .default) throws {
        for directory in [rootDirectory, llamaCppDirectory, modelsDirectory, runtimeDirectory] {
            try Self.createPrivateDirectory(at: directory, fileManager: fileManager)
        }
    }

    /// Creates `runtimeDirectory` (and the root) with mode 0700.
    func createRuntimeDirectories(fileManager: FileManager = .default) throws {
        for directory in [rootDirectory, runtimeDirectory, serverConfigDirectory] {
            try Self.createPrivateDirectory(at: directory, fileManager: fileManager)
        }
    }

    /// Creates `directory`, which must lie below ``rootDirectory``, and every
    /// directory between the two, one level at a time with
    /// ``createPrivateDirectory(at:fileManager:)``: a symbolic link at any
    /// level is refused, as ``isInstalled(model:release:)`` refuses it, so a
    /// download or a build never lands in files that would not count as
    /// installed.
    func createPrivateDirectoryChain(to directory: URL, fileManager: FileManager = .default) throws {
        let rootComponents = rootDirectory.pathComponents
        let components = directory.pathComponents
        guard components.count >= rootComponents.count, components.starts(with: rootComponents) else {
            throw LocalEmbeddingServerError.unsafePath(directory.path)
        }
        var current = rootDirectory
        try Self.createPrivateDirectory(at: current, fileManager: fileManager)
        for component in components.dropFirst(rootComponents.count) {
            current.appendPathComponent(component, isDirectory: true)
            try Self.createPrivateDirectory(at: current, fileManager: fileManager)
        }
    }

    /// Creates `directory` with mode 0700, or restricts an existing one. A
    /// symbolic link or a non-directory fails closed instead of being chmod-ed.
    static func createPrivateDirectory(at directory: URL, fileManager: FileManager) throws {
        let path = directory.path
        if let attributes = try? fileManager.attributesOfItem(atPath: path) {
            guard attributes[.type] as? FileAttributeType == FileAttributeType.typeDirectory else {
                throw LocalEmbeddingServerError.unsafePath(path)
            }
        } else {
            try fileManager.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: NSNumber(value: 0o700)]
            )
        }
        try fileManager.setAttributes([.posixPermissions: NSNumber(value: 0o700)], ofItemAtPath: path)
    }
}
