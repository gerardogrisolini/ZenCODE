//
//  PromptSkillInstaller.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import ToolCore

public struct PromptSkillInstallResult: Sendable {
    public let skill: PromptSkill
    public let destinationURL: URL
    public let sourceURL: URL
}

public enum PromptSkillInstallerError: LocalizedError, Sendable {
    case invalidGitHubURL(String)
    case gitCommandFailed(String)
    case unresolvedGitReference(String)
    case skillNotFound(String)
    case multipleSkillsFound(String)
    case unsafeSkillPath(String)
    case unsafeInstallDestination(source: String, destination: String)

    public var errorDescription: String? {
        switch self {
        case let .invalidGitHubURL(url):
            return "Invalid GitHub skill URL: \(url)."
        case let .gitCommandFailed(message):
            return message
        case let .unresolvedGitReference(reference):
            return "Unable to resolve Git reference '\(reference)' in the skill repository."
        case let .skillNotFound(path):
            return "No SKILL.md found at \(path)."
        case let .multipleSkillsFound(path):
            return "Multiple skills found under \(path). Pass a GitHub /tree/... URL for the specific skill directory."
        case let .unsafeSkillPath(path):
            return "Refusing to install skill outside cloned repository path \(path)."
        case let .unsafeInstallDestination(source, destination):
            return "Refusing to install skill because destination \(destination) would remove source \(source)."
        }
    }
}

public enum PromptSkillInstaller {
    public static func install(
        fromGitHubURL url: URL,
        fileManager: FileManager = .default
    ) async throws -> PromptSkillInstallResult {
        let source = try GitHubSkillSource(url: url)
        let tempRoot = fileManager.temporaryDirectory
            .appendingPathComponent("zencode-skill-\(UUID().uuidString)", isDirectory: true)
            .standardizedFileURL
        let cloneURL = tempRoot.appendingPathComponent("repo", isDirectory: true)
        defer {
            try? fileManager.removeItem(at: tempRoot)
        }

        try fileManager.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        try await runGit(
            ["clone", "--quiet", source.cloneURL.absoluteString, cloneURL.path],
            timeout: 180
        )

        let sourceDirectoryURL = try await resolveSkillDirectory(
            source: source,
            cloneURL: cloneURL,
            fileManager: fileManager
        )
        return try installSkillDirectory(
            from: sourceDirectoryURL,
            sourceURL: source.originalURL,
            fileManager: fileManager
        )
    }

    public static func install(
        fromLocalURL url: URL,
        destinationRootURL: URL? = nil,
        fileManager: FileManager = .default
    ) throws -> PromptSkillInstallResult {
        let standardizedURL = url.standardizedFileURL
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: standardizedURL.path, isDirectory: &isDirectory) else {
            throw PromptSkillInstallerError.skillNotFound(standardizedURL.path)
        }

        if !isDirectory.boolValue,
           standardizedURL.lastPathComponent != "SKILL.md" {
            throw PromptSkillInstallerError.skillNotFound(standardizedURL.path)
        }

        let rootURL = isDirectory.boolValue
            ? standardizedURL
            : standardizedURL.deletingLastPathComponent().standardizedFileURL
        let sourceDirectoryURL = try singleSkillDirectory(
            under: rootURL,
            cloneRootURL: rootURL,
            fileManager: fileManager
        )

        return try installSkillDirectory(
            from: sourceDirectoryURL,
            sourceURL: standardizedURL,
            destinationRootURL: destinationRootURL,
            fileManager: fileManager
        )
    }

    /// Removes prompt skills from the app-owned catalog.
    ///
    /// The source directory recorded on a discovered skill is treated as
    /// untrusted input. Every destination is validated before any item is
    /// removed, so a stale or unsafe skill cannot make the operation delete
    /// outside the catalog (or the catalog root itself). A root may be a link to
    /// a folder. A linked skill is removed as the link it is: the folder it
    /// points to is never touched.
    public static func uninstall(
        skills: [PromptSkill],
        allowedRoots: [URL]? = nil,
        fileManager: FileManager = .default
    ) throws {
        guard !skills.isEmpty else {
            return
        }

        let roots = uniqueStandardizedURLs(
            allowedRoots
                ?? PromptSkillCatalog.appCatalogSearchRoots(fileManager: fileManager)
        )
        let destinations = try skills.map { skill in
            try uninstallDestination(
                for: skill,
                allowedRoots: roots,
                fileManager: fileManager
            )
        }

        var removedPaths: Set<String> = []
        for destination in destinations {
            guard removedPaths.insert(destination.url.path).inserted else {
                continue
            }
            if destination.isSymbolicLink {
                try removeSymbolicLink(at: destination.url)
            } else {
                try fileManager.removeItem(at: destination.url)
            }
        }
    }

    static func installSkillDirectory(
        from sourceDirectoryURL: URL,
        sourceURL: URL,
        destinationRootURL explicitDestinationRootURL: URL? = nil,
        fileManager: FileManager = .default
    ) throws -> PromptSkillInstallResult {
        let standardizedSourceDirectoryURL = sourceDirectoryURL.standardizedFileURL
        let sourceSkillURL = standardizedSourceDirectoryURL
            .appendingPathComponent("SKILL.md")
            .standardizedFileURL
        let payload = try PromptSkillMarkdownParser.parse(url: sourceSkillURL)
        // Resolved once: a symbolic link to a skill folder stands for the
        // folder it points at, both when it is compared and when it is copied
        // (the enumerator does not walk into a linked root).
        let resolvedSourceDirectoryURL = standardizedSourceDirectoryURL
            .resolvingSymlinksInPath()
            .standardizedFileURL
        let destinationRootURL = (
            explicitDestinationRootURL
                ?? PromptSkillCatalog.appCatalogSearchRoots(fileManager: fileManager)[0]
        ).standardizedFileURL
        let destinationURL = destinationRootURL
            .appendingPathComponent(destinationDirectoryName(for: payload), isDirectory: true)
            .standardizedFileURL

        try fileManager.createDirectory(
            at: destinationRootURL,
            withIntermediateDirectories: true
        )

        // Source and destination are compared as directories, not as strings:
        // a symbolic link or another letter case spells the installed folder
        // differently, and replacing it with itself would destroy it. A
        // symbolic link at the destination is not the installed folder: the
        // link is replaced and its target is left alone.
        if let installed = itemIdentity(atPath: destinationURL.path, fileManager: fileManager),
           installed.type == .typeDirectory {
            if itemIdentity(atPath: resolvedSourceDirectoryURL.path, fileManager: fileManager)?
                .isSameItem(as: installed) == true {
                return try installResult(at: destinationURL, sourceURL: sourceURL)
            }
            if hasAncestor(installed, above: resolvedSourceDirectoryURL, fileManager: fileManager) {
                throw PromptSkillInstallerError.unsafeInstallDestination(
                    source: standardizedSourceDirectoryURL.path,
                    destination: destinationURL.path
                )
            }
        }

        try replaceSkillDirectory(
            at: destinationURL,
            withCopyOf: resolvedSourceDirectoryURL,
            fileManager: fileManager
        )
        return try installResult(at: destinationURL, sourceURL: sourceURL)
    }

    /// Reads the installed `SKILL.md`, so the result records the catalog path.
    private static func installResult(
        at destinationURL: URL,
        sourceURL: URL
    ) throws -> PromptSkillInstallResult {
        let installedPayload = try PromptSkillMarkdownParser.parse(
            url: destinationURL.appendingPathComponent("SKILL.md")
        )
        return PromptSkillInstallResult(
            skill: PromptSkill(payload: installedPayload),
            destinationURL: destinationURL,
            sourceURL: sourceURL
        )
    }

    /// Copies the source next to the installed folder and swaps the two only
    /// when the copy is complete and readable, so the installed skill is not
    /// touched by an install that cannot be finished.
    private static func replaceSkillDirectory(
        at destinationURL: URL,
        withCopyOf sourceDirectoryURL: URL,
        fileManager: FileManager
    ) throws {
        let stagingURL = hiddenSiblingURL(of: destinationURL, purpose: "installing")
        // After a successful swap there is nothing left at the staging path.
        defer {
            try? fileManager.removeItem(at: stagingURL)
        }
        try copySkillDirectory(
            from: sourceDirectoryURL,
            to: stagingURL,
            fileManager: fileManager
        )
        _ = try PromptSkillMarkdownParser.parse(
            url: stagingURL.appendingPathComponent("SKILL.md")
        )

        guard itemIdentity(atPath: destinationURL.path, fileManager: fileManager) != nil else {
            try fileManager.moveItem(at: stagingURL, to: destinationURL)
            return
        }
        let replacedURL = hiddenSiblingURL(of: destinationURL, purpose: "replaced")
        try fileManager.moveItem(at: destinationURL, to: replacedURL)
        do {
            try fileManager.moveItem(at: stagingURL, to: destinationURL)
        } catch {
            try? fileManager.moveItem(at: replacedURL, to: destinationURL)
            throw error
        }
        try? fileManager.removeItem(at: replacedURL)
    }

    /// A unique hidden name next to `directoryURL`: the catalog and the
    /// installer skip hidden items, and a sibling is on the same volume, so
    /// moving between the two is a rename. The folder name is cut short to
    /// leave room within the filesystem's name limit.
    private static func hiddenSiblingURL(
        of directoryURL: URL,
        purpose: String
    ) -> URL {
        let name = directoryURL.lastPathComponent.prefix(48)
        return directoryURL
            .deletingLastPathComponent()
            .appendingPathComponent(
                ".\(name).\(purpose)-\(UUID().uuidString)",
                isDirectory: true
            )
    }

    /// Which item a path names, however the path is spelled.
    private struct ItemIdentity {
        let device: UInt64
        let inode: UInt64
        let type: FileAttributeType

        func isSameItem(as other: ItemIdentity) -> Bool {
            device == other.device && inode == other.inode
        }
    }

    /// `nil` when there is nothing at `path`. A final symbolic link is reported
    /// as itself, not followed. Read through `attributesOfItem`, without naming
    /// `struct stat`, whose defining Clang module is not stable under
    /// `MemberImportVisibility` on Linux.
    private static func itemIdentity(
        atPath path: String,
        fileManager: FileManager
    ) -> ItemIdentity? {
        guard let attributes = try? fileManager.attributesOfItem(atPath: path),
              let device = (attributes[.systemNumber] as? NSNumber)?.uint64Value,
              let inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value,
              let type = attributes[.type] as? FileAttributeType else {
            return nil
        }
        return ItemIdentity(device: device, inode: inode, type: type)
    }

    /// Whether one of the directories above `url` is `directory`.
    private static func hasAncestor(
        _ directory: ItemIdentity,
        above url: URL,
        fileManager: FileManager
    ) -> Bool {
        let components = url.pathComponents
        return components.indices.dropFirst().contains { count in
            let ancestorPath = NSString.path(withComponents: Array(components.prefix(count)))
            return itemIdentity(atPath: ancestorPath, fileManager: fileManager)?
                .isSameItem(as: directory) == true
        }
    }

    static func destinationDirectoryName(for payload: PromptSkillPayload) -> String {
        let candidate = payload.canonicalName.nilIfBlank
            ?? payload.title.nilIfBlank
            ?? payload.sourceHash
        let sanitized = candidate
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .unicodeScalars
            .map { scalar -> Character in
                CharacterSet.alphanumerics.contains(scalar)
                    ? Character(String(scalar))
                    : "-"
            }
        let normalized = String(sanitized)
            .replacingOccurrences(of: #"-+"#, with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
            .lowercased()
        return normalized.nilIfBlank ?? payload.sourceHash
    }

    private static func resolveSkillDirectory(
        source: GitHubSkillSource,
        cloneURL: URL,
        fileManager: FileManager
    ) async throws -> URL {
        switch source.selector {
        case .none:
            return try singleSkillDirectory(
                under: cloneURL,
                cloneRootURL: cloneURL,
                fileManager: fileManager
            )
        case let .some(selector):
            let resolved = try await resolveSelector(
                selector,
                cloneURL: cloneURL
            )
            try await runGit(
                ["checkout", "--quiet", resolved.checkoutReference],
                workingDirectory: cloneURL
            )

            let selectedURL = cloneURL
                .appendingPathComponents(resolved.pathComponents, isDirectory: selector.kind == .tree)
                .standardizedFileURL
            let directoryURL = selector.kind == .blob
                ? selectedURL.deletingLastPathComponent().standardizedFileURL
                : selectedURL
            return try singleSkillDirectory(
                under: directoryURL,
                cloneRootURL: cloneURL,
                fileManager: fileManager
            )
        }
    }

    private static func resolveSelector(
        _ selector: GitHubSkillSource.Selector,
        cloneURL: URL
    ) async throws -> (checkoutReference: String, pathComponents: [String]) {
        let components = selector.components
        guard !components.isEmpty else {
            throw PromptSkillInstallerError.unresolvedGitReference("")
        }

        for refLength in stride(from: components.count, through: 1, by: -1) {
            let reference = components.prefix(refLength).joined(separator: "/")
            let pathComponents = Array(components.dropFirst(refLength))
            for checkoutReference in [
                reference,
                "origin/\(reference)",
                "refs/tags/\(reference)",
                "refs/heads/\(reference)"
            ] {
                if await gitReferenceExists(checkoutReference, cloneURL: cloneURL) {
                    return (checkoutReference, pathComponents)
                }
            }
        }

        throw PromptSkillInstallerError.unresolvedGitReference(
            components.joined(separator: "/")
        )
    }

    private static func gitReferenceExists(
        _ reference: String,
        cloneURL: URL
    ) async -> Bool {
        do {
            let result = try await runGitAllowingFailure(
                ["rev-parse", "--verify", "\(reference)^{commit}"],
                workingDirectory: cloneURL
            )
            return result.exitCode == 0
        } catch {
            return false
        }
    }

    private static func singleSkillDirectory(
        under url: URL,
        cloneRootURL: URL,
        fileManager: FileManager
    ) throws -> URL {
        let standardizedURL = url.standardizedFileURL
        let standardizedRootURL = cloneRootURL.standardizedFileURL
        let resolvedURL = standardizedURL.resolvingSymlinksInPath().standardizedFileURL
        let resolvedRootURL = standardizedRootURL.resolvingSymlinksInPath().standardizedFileURL
        guard isContained(standardizedURL, in: standardizedRootURL),
              isContained(resolvedURL, in: resolvedRootURL) else {
            throw PromptSkillInstallerError.unsafeSkillPath(resolvedURL.path)
        }

        let directSkillURL = standardizedURL.appendingPathComponent("SKILL.md")
        if fileManager.fileExists(atPath: directSkillURL.path) {
            try validateSkillFile(
                directSkillURL,
                containedIn: resolvedRootURL
            )
            return standardizedURL
        }

        let skillURLs = skillMarkdownURLs(
            under: standardizedURL,
            fileManager: fileManager
        )
        guard !skillURLs.isEmpty else {
            throw PromptSkillInstallerError.skillNotFound(standardizedURL.path)
        }
        guard skillURLs.count == 1,
              let skillURL = skillURLs.first else {
            throw PromptSkillInstallerError.multipleSkillsFound(standardizedURL.path)
        }
        try validateSkillFile(skillURL, containedIn: resolvedRootURL)
        return skillURL.deletingLastPathComponent().standardizedFileURL
    }

    private static func skillMarkdownURLs(
        under url: URL,
        fileManager: FileManager
    ) -> [URL] {
        guard let enumerator = fileManager.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            return []
        }

        var urls: [URL] = []
        while let candidate = enumerator.nextObject() as? URL {
            if candidate.lastPathComponent == ".git" {
                enumerator.skipDescendants()
                continue
            }
            guard candidate.lastPathComponent == "SKILL.md" else {
                continue
            }
            let values = try? candidate.resourceValues(forKeys: [
                .isSymbolicLinkKey,
                .isRegularFileKey
            ])
            guard values?.isSymbolicLink != true,
                  values?.isRegularFile == true else {
                continue
            }
            urls.append(candidate.standardizedFileURL)
        }
        return urls
    }

    private static func copySkillDirectory(
        from sourceURL: URL,
        to destinationURL: URL,
        fileManager: FileManager
    ) throws {
        try fileManager.createDirectory(
            at: destinationURL,
            withIntermediateDirectories: true
        )
        guard let enumerator = fileManager.enumerator(
            at: sourceURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            return
        }

        while let sourceChildURL = enumerator.nextObject() as? URL {
            if sourceChildURL.lastPathComponent == ".git" {
                enumerator.skipDescendants()
                continue
            }

            let values = try sourceChildURL.resourceValues(forKeys: [
                .isDirectoryKey,
                .isRegularFileKey,
                .isSymbolicLinkKey
            ])
            guard values.isSymbolicLink != true else {
                throw PromptSkillInstallerError.unsafeSkillPath(sourceChildURL.path)
            }
            let relativePath = String(
                sourceChildURL.standardizedFileURL.path.dropFirst(sourceURL.standardizedFileURL.path.count)
            ).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !relativePath.isEmpty else {
                continue
            }
            let destinationChildURL = destinationURL
                .appendingPathComponent(relativePath)
                .standardizedFileURL
            if values.isDirectory == true {
                try fileManager.createDirectory(
                    at: destinationChildURL,
                    withIntermediateDirectories: true
                )
            } else if values.isRegularFile == true {
                try fileManager.copyItem(at: sourceChildURL, to: destinationChildURL)
            } else {
                throw PromptSkillInstallerError.unsafeSkillPath(sourceChildURL.path)
            }
        }
    }

    static func isContained(_ candidate: URL, in root: URL) -> Bool {
        let rootPath = root.path.hasSuffix("/") ? root.path : root.path + "/"
        return candidate.path == root.path || candidate.path.hasPrefix(rootPath)
    }
}

private extension URL {
    func appendingPathComponents(
        _ components: [String],
        isDirectory: Bool
    ) -> URL {
        guard !components.isEmpty else {
            return self
        }

        var url = self
        for (index, component) in components.enumerated() {
            url = url.appendingPathComponent(
                component,
                isDirectory: index == components.count - 1 ? isDirectory : true
            )
        }
        return url
    }
}
