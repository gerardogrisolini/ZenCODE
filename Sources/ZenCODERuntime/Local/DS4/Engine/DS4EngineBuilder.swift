//
//  DS4EngineBuilder.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  Builds `libzencode-ds4.{dylib,so}` on the user's machine: extracts the
//  embedded shim sources and `build-ds4-engine.sh` into `<support>/ds4/shim/`,
//  runs the script against the user's DS4 checkout, signs the library when
//  zen is signed with a certificate (see `DS4EngineTrust`), then checks that
//  it loads and reports the expected ABI version.
//

import Foundation
import ToolCore

/// What to build: the DS4 checkout, the backend and the GPU architecture.
package struct DS4EngineBuildRequest: Sendable, Equatable {
    let rootDirectory: String
    let backend: AgentDS4RuntimeBackend
    /// `nvcc` architecture for the CUDA backend (`nil` builds for `native`).
    let cudaArch: String?
    /// ROCm target for the ROCm backend (`nil` builds for `gfx1151`).
    let rocmArch: String?
    let supportDirectory: URL

    package init(
        rootDirectory: String,
        backend: AgentDS4RuntimeBackend,
        cudaArch: String?,
        rocmArch: String?,
        supportDirectory: URL
    ) {
        self.rootDirectory = rootDirectory
        self.backend = backend
        self.cudaArch = cudaArch
        self.rocmArch = rocmArch
        self.supportDirectory = supportDirectory
    }
}

package enum DS4EngineBuildError: LocalizedError, Equatable, Sendable {
    case unsupportedPlatform(backend: AgentDS4RuntimeBackend)
    case invalidArchitecture(String)
    case shimExtractionFailed(path: String, reason: String)
    case launchFailed(reason: String, manualCommand: String)
    case buildFailed(exitCode: Int32, manualCommand: String)
    case libraryNotProduced(path: String)
    case libraryLoadFailed(path: String, reason: String)
    case abiSymbolMissing(path: String)
    case abiVersionMismatch(path: String, found: Int32, expected: Int32)
    case signingFailed(path: String, reason: String)

    package var errorDescription: String? {
        switch self {
        case let .unsupportedPlatform(backend):
            return "The \(backend.rawValue) backend cannot be built on this operating system."
        case let .invalidArchitecture(value):
            return "Invalid GPU architecture '\(value)': use letters, digits and _ . + : - only."
        case let .shimExtractionFailed(path, reason):
            return "Could not write the DS4 engine sources to \(path): \(reason)"
        case let .launchFailed(reason, manualCommand):
            return "Could not start the DS4 engine build: \(reason)\nRun it manually with:\n\(manualCommand)"
        case let .buildFailed(exitCode, manualCommand):
            return "The DS4 engine build failed (exit status \(exitCode)). Run it manually to see the full log:\n\(manualCommand)"
        case let .libraryNotProduced(path):
            return "The DS4 engine build finished but did not produce \(path)."
        case let .libraryLoadFailed(path, reason):
            return "The DS4 engine library \(path) cannot be loaded: \(reason)"
        case let .abiSymbolMissing(path):
            return "The DS4 engine library \(path) does not export zencode_ds4_abi_version."
        case let .abiVersionMismatch(path, found, expected):
            return "The DS4 engine library \(path) has ABI version \(found), but this ZenCODE needs version \(expected). Rebuild it."
        case let .signingFailed(path, reason):
            return "The DS4 engine \(path) was not signed like this zen, so ZenCODE will not load it: \(reason). Run `zen --setup` again and sign or rebuild it in \"DS4 local runtime\"."
        }
    }
}

package struct DS4EngineBuilder {
    private let processRunner = DS4EngineProcessRunner()
    /// What this zen may load: the engine is signed to match.
    private let trust: DS4EngineTrust

    package init() {
        self.init(trust: .current)
    }

    init(trust: DS4EngineTrust) {
        self.trust = trust
    }

    /// Builds the engine library and returns its URL. `output` receives the
    /// build log line by line. Throws `DS4EngineBuildError` on failure.
    package func build(
        _ request: DS4EngineBuildRequest,
        output: @escaping @Sendable (String) -> Void
    ) async throws -> URL {
        try Self.validate(request)
        let rootDirectory = try AgentDS4PathGuard.canonicalRootDirectory(request.rootDirectory)
        let outputURL = try DS4EngineLibraryLocator.expectedURL(
            rootDirectory: rootDirectory,
            backend: request.backend,
            supportDirectory: request.supportDirectory
        )

        let shimDirectory = DS4EngineLibraryLocator.shimDirectory(supportDirectory: request.supportDirectory)
        output("==> Writing the DS4 engine sources to \(shimDirectory.path)")
        try Self.extractShimSources(to: shimDirectory)

        let scriptURL = shimDirectory.appendingPathComponent(DS4EngineShimSources.buildScriptFileName)
        let arguments = [scriptURL.path] + Self.scriptArguments(
            for: request,
            rootDirectory: rootDirectory,
            shimDirectory: shimDirectory,
            outputURL: outputURL
        )
        let manualCommand = Self.manualCommand(for: request, trust: trust)

        let exitCode: Int32
        do {
            exitCode = try await processRunner.run(
                executable: URL(fileURLWithPath: "/bin/bash"),
                arguments: arguments,
                output: output
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw DS4EngineBuildError.launchFailed(
                reason: error.localizedDescription,
                manualCommand: manualCommand
            )
        }
        guard exitCode == 0 else {
            throw DS4EngineBuildError.buildFailed(exitCode: exitCode, manualCommand: manualCommand)
        }
        guard FileManager.default.fileExists(atPath: outputURL.path) else {
            throw DS4EngineBuildError.libraryNotProduced(path: outputURL.path)
        }
        try await sign(outputURL, output: output)

        output("==> Verifying \(outputURL.lastPathComponent) (dlopen + zencode_ds4_abi_version)")
        let version = try DS4EngineDynamicLibraryVerifier(trust: trust).abiVersion(ofLibraryAt: outputURL)
        guard version == DS4EngineABI.expectedVersion else {
            throw DS4EngineBuildError.abiVersionMismatch(
                path: outputURL.path,
                found: version,
                expected: DS4EngineABI.expectedVersion
            )
        }
        output("==> DS4 engine ready: \(outputURL.path)")
        return outputURL
    }

    /// Whether `library` is one this zen does not load until it is signed.
    package func needsSigning(_ library: URL) -> Bool {
        guard case .signedWith = trust else { return false }
        return (try? trust.check(libraryAtPath: library.path)) == nil
    }

    /// Signs `library` with the certificate of this zen, so that it loads it;
    /// macOS asks the user to confirm the use of the key. Does nothing when
    /// zen loads any library.
    package func sign(_ library: URL, output: @escaping @Sendable (String) -> Void) async throws {
        let certificate: String
        switch trust {
        case .anyLibrary:
            return
        case let .nothing(reason):
            throw DS4EngineTrustError.unverifiable(reason: reason)
        case let .signedWith(value):
            certificate = value
        }
        #if os(macOS)
        // codesign follows links: sign only what zen would then load.
        try DS4EngineTrust.requireOwnFile(library.path)
        output("==> Signing \(library.lastPathComponent) with the certificate of zen")
        output(
            "macOS now asks to use the key that signs zen (\"ZenCODE Local Code Signing\"): enter the "
                + "password of your login keychain and choose \"Allow\", never \"Always Allow\"."
        )
        let exitCode = try await processRunner.run(
            executable: URL(fileURLWithPath: ZenAppInstallation.codesignExecutablePath),
            arguments: Self.signingArguments(library: library, certificate: certificate),
            output: output
        )
        try Task.checkCancellation()
        guard exitCode == 0 else {
            throw DS4EngineBuildError.signingFailed(
                path: library.path,
                reason: "codesign exited with status \(exitCode)"
            )
        }
        do {
            try trust.check(libraryAtPath: library.path)
        } catch {
            throw DS4EngineBuildError.signingFailed(path: library.path, reason: error.localizedDescription)
        }
        #else
        throw DS4EngineTrustError.unverifiable(reason: "no certificate \(certificate) on this system")
        #endif
    }

    #if os(macOS)
    /// Arguments of `codesign` that sign the engine; the same keychain variable
    /// as `Scripts/install.sh`.
    private static func signingArguments(library: URL, certificate: String) -> [String] {
        let keychain = ProcessInfo.processInfo.environment[ZenCodeSigning.keychainEnvironmentKey]?.nilIfBlank
        return ["--force", "--sign", certificate]
            + (keychain.map { ["--keychain", $0] } ?? [])
            + ["--identifier", DS4EngineTrust.signingIdentifier, "--timestamp=none", library.path]
    }
    #endif

    /// A complete shell command that repeats the build by hand, for error messages.
    /// It needs the sources extracted by a previous `build`, which has always
    /// happened by the time a build error is reported.
    package static func manualCommand(for request: DS4EngineBuildRequest) -> String {
        manualCommand(for: request, trust: .current)
    }

    /// With a certificate the command also signs the library, or zen would not
    /// load what it builds.
    static func manualCommand(for request: DS4EngineBuildRequest, trust: DS4EngineTrust) -> String {
        let shimDirectory = DS4EngineLibraryLocator.shimDirectory(supportDirectory: request.supportDirectory)
        let scriptURL = shimDirectory.appendingPathComponent(DS4EngineShimSources.buildScriptFileName)
        let rootDirectory = (try? AgentDS4PathGuard.canonicalRootDirectory(request.rootDirectory))
            ?? request.rootDirectory
        let outputURL = (try? DS4EngineLibraryLocator.expectedURL(
            rootDirectory: rootDirectory,
            backend: request.backend,
            supportDirectory: request.supportDirectory
        )) ?? DS4EngineLibraryLocator.engineDirectory(
            backend: request.backend,
            hash: "<hash>",
            supportDirectory: request.supportDirectory
        ).appendingPathComponent(DS4EngineABI.libraryFileName, isDirectory: false)
        let arguments = scriptArguments(
            for: request,
            rootDirectory: rootDirectory,
            shimDirectory: shimDirectory,
            outputURL: outputURL
        )
        let command = (["/bin/bash", scriptURL.path] + arguments).map(shellQuoted).joined(separator: " ")
        #if os(macOS)
        if case let .signedWith(certificate) = trust {
            let signing = [ZenAppInstallation.codesignExecutablePath]
                + signingArguments(library: outputURL, certificate: certificate)
            return command + " && " + signing.map(shellQuoted).joined(separator: " ")
        }
        #endif
        return command
    }

    /// Arguments of `build-ds4-engine.sh` for a request, without the script path.
    static func scriptArguments(
        for request: DS4EngineBuildRequest,
        rootDirectory: String,
        shimDirectory: URL,
        outputURL: URL
    ) -> [String] {
        var arguments = ["--root", rootDirectory, "--backend", request.backend.rawValue]
        switch request.backend {
        case .cuda:
            if let arch = DS4EngineLibraryLocator.effectiveArch(backend: .cuda, arch: request.cudaArch) {
                arguments += ["--cuda-arch", arch]
            }
        case .rocm:
            if let arch = DS4EngineLibraryLocator.effectiveArch(backend: .rocm, arch: request.rocmArch) {
                arguments += ["--rocm-arch", arch]
            }
        case .metal, .cpu:
            break
        }
        arguments += ["--shim", shimDirectory.path, "--output", outputURL.path]
        return arguments
    }

    /// Writes the embedded shim sources and the build script into `directory`
    /// (script 0755, sources 0644). Existing files are replaced atomically.
    static func extractShimSources(to directory: URL) throws {
        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw DS4EngineBuildError.shimExtractionFailed(path: directory.path, reason: error.localizedDescription)
        }
        for file in DS4EngineShimSources.files {
            let url = directory.appendingPathComponent(file.name, isDirectory: false)
            do {
                try Data(file.contents.utf8).write(to: url, options: .atomic)
                let isScript = file.name == DS4EngineShimSources.buildScriptFileName
                try fileManager.setAttributes(
                    [.posixPermissions: isScript ? 0o755 : 0o644],
                    ofItemAtPath: url.path
                )
            } catch {
                throw DS4EngineBuildError.shimExtractionFailed(path: url.path, reason: error.localizedDescription)
            }
        }
    }

    // MARK: Private

    private static func validate(_ request: DS4EngineBuildRequest) throws {
        // The architecture is checked first: it ends up on a command line.
        let archToValidate: String?
        switch request.backend {
        case .cuda: archToValidate = request.cudaArch
        case .rocm: archToValidate = request.rocmArch
        case .metal, .cpu: archToValidate = nil
        }
        if let arch = archToValidate?.trimmingCharacters(in: .whitespacesAndNewlines),
           !arch.isEmpty,
           !isValidArch(arch)
        {
            throw DS4EngineBuildError.invalidArchitecture(arch)
        }

        #if os(macOS)
        let supported: Set<AgentDS4RuntimeBackend> = [.metal, .cpu]
        #else
        let supported: Set<AgentDS4RuntimeBackend> = [.cuda, .rocm, .cpu]
        #endif
        guard supported.contains(request.backend) else {
            throw DS4EngineBuildError.unsupportedPlatform(backend: request.backend)
        }
    }

    private static func isValidArch(_ value: String) -> Bool {
        value.unicodeScalars.allSatisfy { scalar in
            scalar.isASCII && (
                CharacterSet.alphanumerics.contains(scalar) || "_.+:-".unicodeScalars.contains(scalar)
            )
        }
    }

    /// Single-quotes `value` for a POSIX shell unless it only has safe characters.
    static func shellQuoted(_ value: String) -> String {
        let safe = value.unicodeScalars.allSatisfy { scalar in
            scalar.isASCII && (
                CharacterSet.alphanumerics.contains(scalar) || "_@%+=:,./-".unicodeScalars.contains(scalar)
            )
        }
        if !value.isEmpty, safe {
            return value
        }
        return "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
