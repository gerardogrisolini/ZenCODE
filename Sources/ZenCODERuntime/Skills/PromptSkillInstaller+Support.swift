//
//  PromptSkillInstaller+Support.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import ToolCore

extension PromptSkillInstaller {
    static func uninstallDestination(
        for skill: PromptSkill,
        allowedRoots: [URL],
        fileManager: FileManager
    ) throws -> URL {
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

        for rootURL in allowedRoots {
            let rootValues = try? rootURL.resourceValues(forKeys: [
                .isDirectoryKey,
                .isSymbolicLinkKey
            ])
            guard rootValues?.isSymbolicLink != true,
                  rootValues?.isDirectory == true else {
                continue
            }

            let resolvedRootURL = rootURL
                .resolvingSymlinksInPath()
                .standardizedFileURL
            guard destinationURL.path != rootURL.path,
                  isContained(destinationURL, in: rootURL) else {
                continue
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
            return destinationURL
        }

        throw PromptSkillInstallerError.unsafeSkillPath(destinationURL.path)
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
