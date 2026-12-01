//
//  MemoryProjectIdentifier.swift
//  ZenCODE
//
//  Stable, filesystem-safe identity of a workspace project for the shared
//  memory directory.
//

import Crypto
import Foundation

/// Derives the directory name under `projects/` that a workspace contributes to.
///
/// The identity must be identical on every machine that clones the same
/// repository, and it must not leak the absolute path of the checkout, so it is
/// a truncated SHA-256 digest of something the clones share:
///
/// 1. the normalized URL of the `origin` remote, or
/// 2. the first (root) commit of `HEAD`, or
/// 3. the folder name of the workspace root, for a plain directory.
package enum MemoryProjectIdentifier {
    /// Identifier of the graph shared by every workspace.
    package static let globalID = "global"

    /// Number of hexadecimal characters kept from the digest. 128 bits keep
    /// collisions irrelevant while the name stays short on every filesystem.
    private static let digestLength = 32

    /// The identifier of the project rooted at `workspaceRootURL`.
    ///
    /// Git is only consulted when the root exists as a directory, and the root
    /// commit is asked for only when there is no usable `origin` remote: the
    /// history walk it needs can take a while in a large repository. A missing
    /// git binary, a missing repository, or a failing command all fall through
    /// to the next source. The result always contains only `[0-9a-f]`.
    package static func projectID(
        forWorkspaceRootURL workspaceRootURL: URL,
        fileManager: FileManager = .default
    ) -> String {
        projectID(
            forWorkspaceRootURL: workspaceRootURL,
            fileManager: fileManager,
            runGit: gitOutput
        )
    }

    /// The seam behind ``projectID(forWorkspaceRootURL:fileManager:)`` with the
    /// git runner injected, so tests can see which commands run.
    static func projectID(
        forWorkspaceRootURL workspaceRootURL: URL,
        fileManager: FileManager,
        runGit: ([String]) -> String?
    ) -> String {
        let rootURL = workspaceRootURL.standardizedFileURL
        let folderName = rootURL.lastPathComponent

        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: rootURL.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            return identity(gitRemote: nil, rootCommit: nil, folderName: folderName)
        }

        let gitRemote = runGit(["-C", rootURL.path, "remote", "get-url", "origin"])
        if let gitRemote, canonicalRemoteURL(gitRemote) != nil {
            return identity(gitRemote: gitRemote, rootCommit: nil, folderName: folderName)
        }
        let rootCommit = runGit(["-C", rootURL.path, "rev-list", "--max-parents=0", "HEAD"])
        return identity(
            gitRemote: gitRemote,
            rootCommit: rootCommit,
            folderName: folderName
        )
    }

    /// The identity derived from the first available source, as a truncated
    /// hexadecimal SHA-256 digest.
    ///
    /// Exposed for tests: the function is pure, so the precedence between the
    /// three sources is verifiable without a git checkout.
    static func identity(
        gitRemote: String?,
        rootCommit: String?,
        folderName: String?
    ) -> String {
        if let gitRemote, let canonical = canonicalRemoteURL(gitRemote) {
            return digest(canonical)
        }

        let commit = rootCommit?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !commit.isEmpty {
            return digest(commit)
        }

        let folder = folderName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return digest(folder.isEmpty ? "project" : folder)
    }

    /// Normalizes a git remote URL to `<host>/<path>` in lowercase.
    ///
    /// Every spelling of the same remote maps to the same value, so clones made
    /// over HTTPS, SSH, or the scp-like syntax share one project directory:
    ///
    /// - `https://user:token@GitHub.com/Owner/Repo.git/` -> `github.com/owner/repo`
    /// - `ssh://git@github.com:22/Owner/Repo.git` -> `github.com/owner/repo`
    /// - `git@github.com:Owner/Repo.git` -> `github.com/owner/repo`
    ///
    /// Returns `nil` for anything that is not a network remote (a local path, a
    /// `file://` URL) or that carries no repository path.
    ///
    /// Exposed for tests.
    static func canonicalRemoteURL(_ remote: String) -> String? {
        let trimmed = remote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\\") else { return nil }

        let host: String
        let rawPath: String

        if let schemeSeparator = trimmed.range(of: "://") {
            let remainder = String(trimmed[schemeSeparator.upperBound...])
            let pathStart = remainder.firstIndex(of: "/") ?? remainder.endIndex
            let authority = String(remainder[..<pathStart])
            rawPath = pathStart < remainder.endIndex
                ? String(remainder[pathStart...])
                : ""

            // Drop the user information and the optional port. IPv6 literals
            // are not a supported spelling of a git remote.
            let hostAndPort = authority.split(separator: "@").last.map(String.init) ?? ""
            guard !hostAndPort.hasPrefix("[") else { return nil }
            if let portSeparator = hostAndPort.firstIndex(of: ":") {
                host = String(hostAndPort[..<portSeparator])
            } else {
                host = hostAndPort
            }
        } else {
            // scp-like syntax: `user@host:path`. A colon alone cannot identify a
            // remote, and a leading slash is a local path.
            guard !trimmed.hasPrefix("/"),
                  let colon = trimmed.firstIndex(of: ":") else { return nil }
            let authority = String(trimmed[..<colon])
            rawPath = String(trimmed[trimmed.index(after: colon)...])
            guard !authority.isEmpty, !authority.contains("/") else { return nil }
            host = authority.split(separator: "@").last.map(String.init) ?? ""
        }

        let normalizedHost = host
            .trimmingCharacters(in: .whitespaces)
            .lowercased()
        guard !normalizedHost.isEmpty else { return nil }

        // Strip a query or fragment, then the `.git` suffix and any trailing
        // slash, keeping the path components' order and names.
        let pathWithoutQuery = rawPath.split(
            whereSeparator: { $0 == "?" || $0 == "#" }
        ).first.map(String.init) ?? ""
        var components = pathWithoutQuery
            .lowercased()
            .split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)
        guard var lastComponent = components.popLast() else { return nil }
        if lastComponent.hasSuffix(".git") {
            lastComponent = String(lastComponent.dropLast(4))
        }
        if !lastComponent.isEmpty {
            components.append(lastComponent)
        }
        guard !components.isEmpty else { return nil }

        return normalizedHost + "/" + components.joined(separator: "/")
    }

    // MARK: - Helpers

    /// The hexadecimal SHA-256 digest of `value`, truncated to `digestLength`.
    private static func digest(_ value: String) -> String {
        let hex = SHA256.hash(data: Data(value.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        return String(hex.prefix(digestLength))
    }

    /// Runs a git command, discards its standard error, and returns the
    /// lexicographically smallest non-empty output line. Taking the minimum
    /// makes the value independent of the ordering git happens to use when a
    /// history has more than one root commit.
    private static func gitOutput(_ arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["git"] + arguments
        var gitEnvironment = ProcessInfo.processInfo.environment
        // Never prompt for credentials and never take optional index locks:
        // identity must be a read-only, offline operation.
        gitEnvironment["GIT_TERMINAL_PROMPT"] = "0"
        gitEnvironment["GIT_OPTIONAL_LOCKS"] = "0"
        process.environment = gitEnvironment
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return nil
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0,
              let text = String(data: data, encoding: .utf8) else {
            return nil
        }
        return text
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .min()
    }
}
