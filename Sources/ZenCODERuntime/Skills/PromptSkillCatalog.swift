//
//  PromptSkillCatalog.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

#if canImport(CryptoKit)

import CryptoKit
#else
import Crypto
#endif
import Foundation

/// Something ``PromptSkillCatalog/discover(searchRoots:fileManager:)`` left out
/// of the catalog, and why.
public struct PromptSkillCatalogIssue: Hashable, Sendable {
    public enum Reason: Hashable, Sendable {
        /// A `SKILL.md` or a folder could not be read; the description of the
        /// error.
        case unreadable(String)
        /// Another `SKILL.md`, at `usedPath`, names the same skill and is the
        /// one used.
        case duplicate(usedPath: String)
        /// A symbolic link to a folder that holds no `SKILL.md`. A linked
        /// folder is a skill only when it holds one, and is never searched
        /// further.
        case symbolicLink
        /// A symbolic link to something that does not exist.
        case brokenSymbolicLink
    }

    /// The `SKILL.md`, folder, or link that was left out.
    public let path: String
    public let reason: Reason

    public init(path: String, reason: Reason) {
        self.path = path
        self.reason = reason
    }
}

/// The installed skills and what could not be loaded as one.
public struct PromptSkillCatalogReport: Hashable, Sendable {
    /// The skills, by title and then by name.
    public let skills: [PromptSkill]
    /// What was left out, by path.
    public let issues: [PromptSkillCatalogIssue]

    public init(skills: [PromptSkill], issues: [PromptSkillCatalogIssue]) {
        self.skills = skills
        self.issues = issues
    }
}

public enum PromptSkillCatalog {
    public static func appCatalogSearchRoots(fileManager: FileManager = .default) -> [URL] {
        let skillsDirectoryURL = AppStorageDirectory
            .appSupportDirectoryURL(fileManager: fileManager)
            .appendingPathComponent("skills", isDirectory: true)
            .standardizedFileURL
        return [skillsDirectoryURL]
    }

    public static func defaultSearchRoots(fileManager: FileManager = .default) -> [URL] {
        var searchRoots = appCatalogSearchRoots(fileManager: fileManager)

        #if os(macOS)
        let homeDirectory = UserHomeDirectory.current(fileManager: fileManager)
        let codexHome = homeDirectory
            .appendingPathComponent(".codex", isDirectory: true)
            .standardizedFileURL
        searchRoots.append(contentsOf: [
            codexHome.appendingPathComponent("skills", isDirectory: true),
            codexHome.appendingPathComponent("vendor_imports", isDirectory: true),
            codexHome
                .appendingPathComponent(".tmp", isDirectory: true)
                .appendingPathComponent("plugins", isDirectory: true)
        ])
        #endif

        return uniqueStandardizedURLs(searchRoots)
    }

    /// The skills of ``discover(searchRoots:fileManager:)``, without what it
    /// left out.
    public static func discoverSkills(
        searchRoots: [URL]? = nil,
        fileManager: FileManager = .default
    ) -> [PromptSkill] {
        discover(searchRoots: searchRoots, fileManager: fileManager).skills
    }

    /// Reads the skills installed under `searchRoots`
    /// (``defaultSearchRoots(fileManager:)`` without them) and reports what
    /// could not be loaded.
    ///
    /// The search roots are read in order. A folder below a root that holds a
    /// `SKILL.md` is a skill and is not searched further: what is below it is
    /// one of its resources, not another skill. Folders without one are
    /// searched, so skills can be grouped. A `SKILL.md` in a root itself is a
    /// skill too, and the folders next to it are still searched. Hidden items
    /// are skipped.
    ///
    /// A symbolic link to a folder that holds a `SKILL.md` is a skill, read
    /// through the link; a linked folder without one is never searched. A
    /// search root may itself be a link to a folder. What is found through a
    /// link is spelled below the link, not below its target.
    ///
    /// The canonical name is the only identity: skills are deduplicated by
    /// their name, compared with ``skillNameKey(_:)``. Of the files that name
    /// the same skill, the one in the earlier search root is used; then the one
    /// in the folder `/skills install` writes to (`<root>/<name>`); then the
    /// one in the shallower folder; then the first in path order. The choice
    /// does not depend on the order in which the file system lists the entries.
    public static func discover(
        searchRoots: [URL]? = nil,
        fileManager: FileManager = .default
    ) -> PromptSkillCatalogReport {
        let roots = uniqueStandardizedURLs(
            searchRoots ?? defaultSearchRoots(fileManager: fileManager)
        )
        var findings = Findings()
        for (rootIndex, searchRoot) in roots.enumerated() {
            read(searchRoot, rootIndex: rootIndex, into: &findings, fileManager: fileManager)
        }

        var issues = findings.issues
        var candidates: [Candidate] = []
        for file in findings.skillFiles {
            do {
                let payload = try PromptSkillMarkdownParser.parse(url: file.url)
                let isInstallFolder = file.depth == 1
                    && file.url.deletingLastPathComponent().lastPathComponent
                        == PromptSkillInstaller.destinationDirectoryName(for: payload)
                candidates.append(
                    Candidate(
                        skill: PromptSkill(payload: payload),
                        file: file,
                        isInstallFolder: isInstallFolder
                    )
                )
            } catch {
                issues.append(
                    PromptSkillCatalogIssue(
                        path: file.url.path,
                        reason: .unreadable(error.localizedDescription)
                    )
                )
            }
        }

        var used: [String: Candidate] = [:]
        for candidate in candidates.sorted(by: { $0.precedence < $1.precedence }) {
            let key = skillNameKey(candidate.skill.canonicalName)
            guard let preferred = used[key] else {
                used[key] = candidate
                continue
            }
            issues.append(
                PromptSkillCatalogIssue(
                    path: candidate.file.url.path,
                    reason: .duplicate(usedPath: preferred.file.url.path)
                )
            )
        }

        let skills = used.values.map(\.skill).sorted { lhs, rhs in
            let titleComparison = lhs.title.localizedStandardCompare(rhs.title)
            if titleComparison != .orderedSame {
                return titleComparison == .orderedAscending
            }
            return lhs.canonicalName.localizedStandardCompare(rhs.canonicalName) == .orderedAscending
        }
        return PromptSkillCatalogReport(
            skills: skills,
            issues: issues.sorted { $0.path < $1.path }
        )
    }

    /// The locale ``skillNameKey(_:)`` folds with, so that the key of a name
    /// does not depend on the locale of the user.
    private static let nameKeyLocale = Locale(identifier: "en_US_POSIX")

    /// The key a skill name is compared with everywhere: the catalog, profiles,
    /// `/skills` and `--skills`, saved sessions, and `skills.read`. Case and
    /// accents do not count, and any run of characters that are not letters or
    /// digits counts as one separator, so `pdf_tools`, `PDF Tools`, and
    /// `pdf-tools` name the same skill.
    package static func skillNameKey(_ name: String) -> String {
        let key = TerminalSelection.lookupKey(name, locale: nameKeyLocale)
        return key.isEmpty ? name.lowercased() : key
    }

    /// A `SKILL.md` found under a search root.
    private struct SkillFile {
        let url: URL
        /// The position of its search root: the lower, the preferred.
        let rootIndex: Int
        /// How far below the search root its folder is; `0` for the root.
        let depth: Int
    }

    /// A skill that was read, before the files naming it are compared.
    private struct Candidate {
        let skill: PromptSkill
        let file: SkillFile
        /// Whether its folder is the one `/skills install` writes to.
        let isInstallFolder: Bool

        /// The lowest one is used among the files that name the same skill.
        var precedence: (Int, Int, Int, String) {
            (file.rootIndex, isInstallFolder ? 0 : 1, file.depth, file.url.path)
        }
    }

    /// What reading the search roots finds.
    private struct Findings {
        private(set) var skillFiles: [SkillFile] = []
        private(set) var issues: [PromptSkillCatalogIssue] = []
        /// Each path is taken once, even when the search roots overlap.
        private var paths: Set<String> = []

        mutating func add(_ file: SkillFile) {
            if paths.insert(file.url.path).inserted {
                skillFiles.append(file)
            }
        }

        mutating func leaveOut(_ url: URL, because reason: PromptSkillCatalogIssue.Reason) {
            if paths.insert(url.path).inserted {
                issues.append(PromptSkillCatalogIssue(path: url.path, reason: reason))
            }
        }
    }

    /// Adds what `searchRoot` holds to `findings`, without reading any file.
    private static func read(
        _ searchRoot: URL,
        rootIndex: Int,
        into findings: inout Findings,
        fileManager: FileManager
    ) {
        // The folder the enumerator walks: the one a linked root points to,
        // since it does not walk into a link.
        let folderURL: URL
        switch itemType(at: searchRoot, fileManager: fileManager) {
        case .typeSymbolicLink?:
            guard fileManager.fileExists(atPath: searchRoot.path) else {
                findings.leaveOut(searchRoot, because: .brokenSymbolicLink)
                return
            }
            guard isDirectory(at: searchRoot, fileManager: fileManager) else {
                return
            }
            folderURL = searchRoot.resolvingSymlinksInPath()
        case .typeDirectory?:
            folderURL = searchRoot
        default:
            return
        }

        let directSkillURL = searchRoot.appendingPathComponent("SKILL.md")
        if isRegularFile(at: directSkillURL, fileManager: fileManager) {
            findings.add(SkillFile(url: directSkillURL, rootIndex: rootIndex, depth: 0))
        }

        var failures: [(url: URL, description: String)] = []
        guard let enumerator = fileManager.enumerator(
            at: folderURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles, .skipsPackageDescendants],
            errorHandler: { url, error in
                failures.append((url, error.localizedDescription))
                return true
            }
        ) else {
            return
        }

        // The enumeration is pre-order: a folder comes before its content, so
        // the content of a skill folder can still be skipped.
        while let itemURL = enumerator.nextObject() as? URL {
            let depth = enumerator.level
            let url = spelled(itemURL, depth: depth, below: searchRoot)
            switch itemType(at: url, fileManager: fileManager) {
            case .typeSymbolicLink?:
                // The enumerator does not walk into a link, so a linked folder
                // is a skill or is left out: nothing below it is searched.
                if !fileManager.fileExists(atPath: url.path) {
                    findings.leaveOut(url, because: .brokenSymbolicLink)
                } else if isDirectory(at: url, fileManager: fileManager) {
                    let skillURL = url.appendingPathComponent("SKILL.md")
                    if isRegularFile(at: skillURL, fileManager: fileManager) {
                        findings.add(SkillFile(url: skillURL, rootIndex: rootIndex, depth: depth))
                    } else {
                        findings.leaveOut(url, because: .symbolicLink)
                    }
                }
            case .typeDirectory?:
                let skillURL = url.appendingPathComponent("SKILL.md")
                if isRegularFile(at: skillURL, fileManager: fileManager) {
                    findings.add(SkillFile(url: skillURL, rootIndex: rootIndex, depth: depth))
                    enumerator.skipDescendants()
                }
            default:
                break
            }
        }

        // An error comes without its level; the resolved paths give it.
        let rootDepth = searchRoot.resolvingSymlinksInPath().pathComponents.count
        for failure in failures {
            let depth = failure.url.resolvingSymlinksInPath().pathComponents.count - rootDepth
            findings.leaveOut(
                spelled(failure.url, depth: max(depth, 0), below: searchRoot),
                because: .unreadable(failure.description)
            )
        }
    }

    /// `url`, found `depth` levels below `searchRoot`, spelled below the search
    /// root as it was given. The enumerator may answer with the resolved root
    /// (`/private/var` for `/var`, the target of a linked parent folder), and
    /// `uninstall` only removes folders spelled below the catalog root.
    private static func spelled(_ url: URL, depth: Int, below searchRoot: URL) -> URL {
        url.pathComponents.suffix(depth).reduce(searchRoot) { parentURL, component in
            parentURL.appendingPathComponent(component)
        }
    }

    /// The type of the item at `url` itself, a symbolic link not followed;
    /// `nil` when there is nothing there.
    private static func itemType(
        at url: URL,
        fileManager: FileManager
    ) -> FileAttributeType? {
        (try? fileManager.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType
    }

    /// Whether `url` is a directory or a symbolic link to one.
    private static func isDirectory(
        at url: URL,
        fileManager: FileManager
    ) -> Bool {
        var isDirectory: ObjCBool = false
        return fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory)
            && isDirectory.boolValue
    }

    private static func isRegularFile(
        at url: URL,
        fileManager: FileManager
    ) -> Bool {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory),
              !isDirectory.boolValue else {
            return false
        }
        return true
    }
}
