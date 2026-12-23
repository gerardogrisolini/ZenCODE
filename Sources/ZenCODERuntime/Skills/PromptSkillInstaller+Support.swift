//
//  PromptSkillInstaller+Support.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import ToolCore

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

extension PromptSkillInstaller {
    /// What `uninstall` removes for one skill.
    struct UninstallDestination {
        /// The item in the catalog, spelled below its root.
        let url: URL
        /// Whether it is a symbolic link to a skill folder, of which only the
        /// link is removed.
        let isSymbolicLink: Bool
    }

    static func uninstallDestination(
        for skill: PromptSkill,
        allowedRoots: [URL],
        fileManager: FileManager
    ) throws -> UninstallDestination {
        guard let sourceDirectoryPath = skill.sourceDirectoryPath?.nilIfBlank else {
            throw PromptSkillInstallerError.skillNotFound(skill.canonicalName)
        }

        let destinationURL = URL(
            fileURLWithPath: sourceDirectoryPath,
            isDirectory: true
        ).standardizedFileURL
        let resolvedDestinationURL = destinationURL
            .resolvingSymlinksInPath()
            .standardizedFileURL
        // Asked of the path: the resource values of a directory URL may be
        // those of the folder a link points to.
        let itemType = (try? fileManager.attributesOfItem(atPath: destinationURL.path))?[.type]
        let isSymbolicLink = (itemType as? FileAttributeType) == .typeSymbolicLink

        for rootURL in allowedRoots {
            // A root may be a link to a folder: what counts is the folder.
            let resolvedRootURL = rootURL
                .resolvingSymlinksInPath()
                .standardizedFileURL
            var rootIsDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: resolvedRootURL.path, isDirectory: &rootIsDirectory),
                  rootIsDirectory.boolValue,
                  destinationURL.path != rootURL.path,
                  isContained(destinationURL, in: rootURL) else {
                continue
            }

            if isSymbolicLink {
                // The link has to be in the catalog itself, not reached through
                // a linked folder that leads outside, and stand for a skill.
                let resolvedParentURL = destinationURL
                    .deletingLastPathComponent()
                    .resolvingSymlinksInPath()
                    .standardizedFileURL
                guard isContained(resolvedParentURL, in: resolvedRootURL) else {
                    throw PromptSkillInstallerError.unsafeSkillPath(destinationURL.path)
                }
                try validateSkillFile(
                    destinationURL.appendingPathComponent("SKILL.md"),
                    containedIn: resolvedDestinationURL
                )
                return UninstallDestination(url: destinationURL, isSymbolicLink: true)
            }

            guard isContained(resolvedDestinationURL, in: resolvedRootURL) else {
                throw PromptSkillInstallerError.unsafeSkillPath(
                    resolvedDestinationURL.path
                )
            }

            let values = try? destinationURL.resourceValues(forKeys: [
                .isDirectoryKey,
                .isSymbolicLinkKey
            ])
            guard values?.isSymbolicLink != true,
                  values?.isDirectory == true else {
                throw PromptSkillInstallerError.unsafeSkillPath(destinationURL.path)
            }

            let skillURL = destinationURL.appendingPathComponent("SKILL.md")
            try validateSkillFile(skillURL, containedIn: resolvedRootURL)
            return UninstallDestination(url: destinationURL, isSymbolicLink: false)
        }

        throw PromptSkillInstallerError.unsafeSkillPath(destinationURL.path)
    }

    /// Removes the symbolic link at `url` itself. `unlink` does not follow a
    /// link and does not remove a folder, so what the link points to is never
    /// touched.
    static func removeSymbolicLink(at url: URL) throws {
        // `path` has no trailing slash, which would name the folder instead.
        guard unlink(url.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    static func validateSkillFile(
        _ skillURL: URL,
        containedIn rootURL: URL
    ) throws {
        let resolvedSkillURL = skillURL.resolvingSymlinksInPath().standardizedFileURL
        guard isContained(resolvedSkillURL, in: rootURL),
              let values = try? skillURL.resourceValues(forKeys: [
                  .isSymbolicLinkKey,
                  .isRegularFileKey,
                  .fileSizeKey
              ]),
              values.isSymbolicLink != true,
              values.isRegularFile == true,
              let size = values.fileSize,
              size <= PromptSkillMarkdownParser.maximumSkillMarkdownBytes else {
            throw PromptSkillInstallerError.unsafeSkillPath(skillURL.path)
        }
    }

    static func runGit(
        _ arguments: [String],
        workingDirectory: URL? = nil,
        timeout: TimeInterval = 60
    ) async throws {
        let result = try await runGitAllowingFailure(
            arguments,
            workingDirectory: workingDirectory,
            timeout: timeout
        )
        guard result.exitCode == 0 else {
            throw PromptSkillInstallerError.gitCommandFailed(
                gitFailureMessage(result)
            )
        }
    }

    static func runGitAllowingFailure(
        _ arguments: [String],
        workingDirectory: URL? = nil,
        timeout: TimeInterval = 60
    ) async throws -> AsyncProcessResult {
        try await AsyncProcessRunner.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/env"),
            arguments: ["git"] + arguments,
            workingDirectory: workingDirectory,
            timeout: timeout,
            stdoutLineLimit: 200
        )
    }

    private static func gitFailureMessage(_ result: AsyncProcessResult) -> String {
        let stderr = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        let stdout = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let details = stderr.nilIfBlank ?? stdout.nilIfBlank ?? "git exited with \(result.exitCode)"
        return "Unable to install skill: \(details)"
    }
}
