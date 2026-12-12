//
//  SwiftFeatureManagementTools+Build.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The `swift build` of a feature package for the management tools, with the
//  invocation and the executor seam used in tests.
//

import FeatureKit
import Foundation
import ToolCore

extension SwiftFeatureRuntime {
    func buildFeature(
        arguments: [String: Any]
    ) async throws -> SwiftFeatureBuildReport {
        try await buildFeature(
            manifestURL: featureManifestURL(arguments: arguments),
            arguments: arguments
        )
    }

    /// Builds the feature package of `manifestURL`; `arguments` supplies only
    /// the timeout. The manifest and the package are validated here; the
    /// `swift build` itself runs through ``featureBuildExecutor`` when one is
    /// installed, otherwise for real.
    func buildFeature(
        manifestURL: URL,
        arguments: [String: Any]
    ) async throws -> SwiftFeatureBuildReport {
        guard let record = SwiftFeatureRegistry.featureRecord(
            manifestURL: manifestURL,
            fileManager: fileManager
        ) else {
            throw DirectToolError.permissionDenied(
                "Feature manifest is missing or invalid: \(manifestURL.path)"
            )
        }

        let validationReport = try validateFeature(
            arguments: ["manifestPath": manifestURL.path]
        )
        let blockingErrors = validationReport.errors.filter {
            !$0.hasPrefix("Executable is missing or not executable:")
        }
        guard blockingErrors.isEmpty else {
            throw DirectToolError.permissionDenied(
                "Feature validation failed before build:\n\(blockingErrors.joined(separator: "\n"))"
            )
        }

        let build = record.build ?? SwiftFeatureBuildManifest(
            product: record.id,
            configuration: "release",
            executablePath: record.executableURL.path
        )
        guard build.system.lowercased() == "swiftpm" else {
            throw DirectToolError.permissionDenied(
                "Unsupported build system '\(build.system)'. Only swiftpm is currently supported."
            )
        }

        let featureDirectoryURL = manifestURL.deletingLastPathComponent()
        let packageDirectoryURL = Self.resolveBuildPackageDirectory(
            build: build,
            featureDirectoryURL: featureDirectoryURL
        )
        let toolsVersionErrors = Self.validatePackageSwiftToolsVersion(
            packageDirectoryURL: packageDirectoryURL
        )
        guard toolsVersionErrors.isEmpty else {
            throw DirectToolError.permissionDenied(
                toolsVersionErrors.joined(separator: "\n")
            )
        }

        let configuration = build.configuration ?? "release"
        let product = build.product ?? record.id
        let commandArguments = [
            "build",
            "-c",
            configuration,
            "--product",
            product
        ] + build.arguments
        let timeout = TimeInterval(arguments.int("timeoutSeconds", "timeout") ?? 300)
        let invocation = SwiftFeatureBuildInvocation(
            featureID: record.id,
            packageDirectoryURL: packageDirectoryURL,
            executableURL: record.executableURL,
            configuration: configuration,
            commandArguments: commandArguments,
            timeout: timeout
        )
        if let featureBuildExecutor {
            return try await featureBuildExecutor(invocation)
        }
        return try await runFeatureBuild(invocation)
    }

    /// Installs the build ``buildFeature(manifestURL:arguments:)`` runs once
    /// it has validated a package; `nil` restores the real `swift build`.
    /// Internal seam for tests.
    func setFeatureBuildExecutor(_ executor: SwiftFeatureBuildExecutor?) {
        featureBuildExecutor = executor
    }

    /// Arguments for retrying a failed `swift build` once with SwiftPM's
    /// native build system, or `nil` when the failure is not the linker probe.
    ///
    /// Swift Build probes the linker with `ld -version_details` and aborts when
    /// it cannot parse the answer as JSON, as observed with Swift 6.4.3 and GNU
    /// binutils 2.46 on Omarchy (Arch ARM). The native build system has no such
    /// probe. `Scripts/install-linux.sh` applies the same single retry to `zen`;
    /// other failures, timeouts, and builds that already name a build system
    /// are never retried.
    package static func nativeBuildSystemRetryArguments(
        after commandArguments: [String],
        exitCode: Int32,
        timedOut: Bool,
        output: String
    ) -> [String]? {
        guard exitCode != 0,
              !timedOut,
              commandArguments.first == "build",
              !commandArguments.contains(where: {
                  $0 == "--build-system" || $0.hasPrefix("--build-system=")
              }),
              output.range(
                  of: #"Could not parse output of `([^\s`]+/)?ld(\.lld|\.bfd)? -version_details` as JSON"#,
                  options: .regularExpression
              ) != nil else {
            return nil
        }
        return ["build", "--build-system", "native"] + commandArguments.dropFirst()
    }

    /// The real build of `invocation`: `swift build`, then `strip` for a
    /// release build.
    private func runFeatureBuild(
        _ invocation: SwiftFeatureBuildInvocation
    ) async throws -> SwiftFeatureBuildReport {
        let featureID = invocation.featureID
        let packageDirectoryURL = invocation.packageDirectoryURL
        let executableURL = invocation.executableURL
        let configuration = invocation.configuration
        var commandArguments = invocation.commandArguments
        let timeout = invocation.timeout
        let baseEnvironment = ProcessInfo.processInfo.environment
        let swiftExecutableURL = try Self.swiftExecutableURL(
            fileManager: fileManager,
            environment: baseEnvironment
        )
        var processEnvironment = DeveloperToolEnvironment.processEnvironment(base: baseEnvironment)
        let swiftBinPath = swiftExecutableURL.deletingLastPathComponent().path
        let processSearchPaths = processEnvironment["PATH"]?
            .split(separator: ":")
            .map(String.init) ?? []
        if !processSearchPaths.contains(swiftBinPath) {
            processEnvironment["PATH"] = ([swiftBinPath] + processSearchPaths)
                .joined(separator: ":")
        }
        let buildEnvironment = processEnvironment
        let launchSwiftBuild = { (arguments: [String], timeout: TimeInterval) async throws -> AsyncProcessResult in
            do {
                return try await AsyncProcessRunner.run(
                    executableURL: swiftExecutableURL,
                    arguments: arguments,
                    workingDirectory: packageDirectoryURL,
                    environment: buildEnvironment,
                    timeout: timeout
                )
            } catch {
                throw DirectToolError.processFailed(
                    "Could not launch Swift at \(swiftExecutableURL.path) to build feature "
                        + "'\(featureID)' in \(packageDirectoryURL.path): \(error.localizedDescription)"
                )
            }
        }
        let buildStartedAt = Date()
        var result = try await launchSwiftBuild(commandArguments, timeout)
        var buildStdout = result.stdout
        var buildStderr = result.stderr
        if let nativeArguments = Self.nativeBuildSystemRetryArguments(
            after: commandArguments,
            exitCode: result.exitCode,
            timedOut: result.timedOut,
            output: result.stdout + "\n" + result.stderr
        ) {
            // The retry shares the original time budget.
            let remainingTimeout = timeout - Date().timeIntervalSince(buildStartedAt)
            if remainingTimeout > 0 {
                commandArguments = nativeArguments
                result = try await launchSwiftBuild(commandArguments, remainingTimeout)
                buildStdout += result.stdout
                buildStderr += "\nLinker version probe failed; retried with the native build system.\n"
                    + result.stderr
            }
        }
        let executableAvailable = fileManager.isExecutableFile(
            atPath: executableURL.path
        )

        guard result.exitCode == 0,
              executableAvailable,
              configuration.lowercased() == "release" else {
            return SwiftFeatureBuildReport(
                ok: result.exitCode == 0 && executableAvailable,
                id: featureID,
                command: ["swift"] + commandArguments,
                workingDirectory: packageDirectoryURL.path,
                executablePath: executableURL.path,
                exitCode: result.exitCode,
                timedOut: result.timedOut,
                stdout: buildStdout,
                stderr: executableAvailable
                    ? buildStderr
                    : buildStderr + "\nExecutable not found after build: \(executableURL.path)"
            )
        }

        let stripExecutableURL = URL(fileURLWithPath: "/usr/bin/strip")
        guard fileManager.isExecutableFile(atPath: stripExecutableURL.path) else {
            return SwiftFeatureBuildReport(
                ok: false,
                id: featureID,
                command: ["swift"] + commandArguments,
                workingDirectory: packageDirectoryURL.path,
                executablePath: executableURL.path,
                exitCode: 1,
                timedOut: false,
                stdout: buildStdout,
                stderr: buildStderr + "\nRelease builds require strip at \(stripExecutableURL.path)."
            )
        }

        let stripResult: AsyncProcessResult
        do {
            stripResult = try await AsyncProcessRunner.run(
                executableURL: stripExecutableURL,
                arguments: ["-S", executableURL.path],
                workingDirectory: packageDirectoryURL,
                environment: processEnvironment,
                timeout: timeout
            )
        } catch {
            return SwiftFeatureBuildReport(
                ok: false,
                id: featureID,
                command: ["swift"] + commandArguments,
                workingDirectory: packageDirectoryURL.path,
                executablePath: executableURL.path,
                exitCode: 1,
                timedOut: false,
                stdout: buildStdout,
                stderr: buildStderr + "\nCould not launch strip: \(error.localizedDescription)"
            )
        }

        return SwiftFeatureBuildReport(
            ok: stripResult.exitCode == 0 && !stripResult.timedOut,
            id: featureID,
            command: ["swift"] + commandArguments,
            workingDirectory: packageDirectoryURL.path,
            executablePath: executableURL.path,
            exitCode: stripResult.exitCode,
            timedOut: stripResult.timedOut,
            stdout: buildStdout + stripResult.stdout,
            stderr: buildStderr + stripResult.stderr
        )
    }
}

/// One `swift build` of a feature package, as
/// ``SwiftFeatureRuntime/buildFeature(manifestURL:arguments:)`` prepared it
/// after validating the manifest and the package.
struct SwiftFeatureBuildInvocation: Sendable {
    let featureID: String
    let packageDirectoryURL: URL
    /// The executable the build must produce.
    let executableURL: URL
    let configuration: String
    /// The `swift` arguments (`build -c <configuration> --product <product>`
    /// followed by the manifest's build arguments).
    let commandArguments: [String]
    let timeout: TimeInterval
}

/// Runs a ``SwiftFeatureBuildInvocation`` and reports it, in place of the
/// real `swift build`. Internal test seam of ``SwiftFeatureRuntime``.
typealias SwiftFeatureBuildExecutor = @Sendable (
    SwiftFeatureBuildInvocation
) async throws -> SwiftFeatureBuildReport
