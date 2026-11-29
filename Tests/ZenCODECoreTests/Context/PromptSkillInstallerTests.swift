//
//  PromptSkillInstallerTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
@testable import ZenCODECore
@testable import ZenCODERuntime
import Testing

@Suite
struct PromptSkillInstallerTests {
    @Test
    func githubSourceParsesTreeURLWithNestedSkillPath() throws {
        let source = try GitHubSkillSource(
            url: #require(URL(string: "https://github.com/example/skills/tree/main/tools/browser"))
        )

        #expect(source.owner == "example")
        #expect(source.repository == "skills")
        #expect(
            source.selector == GitHubSkillSource.Selector(
                kind: .tree,
                components: ["main", "tools", "browser"]
            )
        )
    }

    @Test
    func localInstallCopiesSkillDirectoryToDestinationRoot() throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("skill-installer-tests-\(UUID().uuidString)", isDirectory: true)
        let sourceURL = rootURL.appendingPathComponent("Source Skill", isDirectory: true)
        let assetsURL = sourceURL.appendingPathComponent("assets", isDirectory: true)
        let destinationRootURL = rootURL.appendingPathComponent("Installed Skills", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: rootURL)
        }

        try FileManager.default.createDirectory(
            at: assetsURL,
            withIntermediateDirectories: true
        )
        try """
        ---
        name: Local Skill
        description: Imported from disk.
        ---

        # Local Skill

        Use local instructions.
        """
        .write(
            to: sourceURL.appendingPathComponent("SKILL.md"),
            atomically: true,
            encoding: .utf8
        )
        try "asset".write(
            to: assetsURL.appendingPathComponent("example.txt"),
            atomically: true,
            encoding: .utf8
        )

        let result = try PromptSkillInstaller.install(
            fromLocalURL: sourceURL,
            destinationRootURL: destinationRootURL
        )
        let installedURL = destinationRootURL.appendingPathComponent("local-skill", isDirectory: true)

        #expect(result.skill.title == "Local Skill")
        #expect(result.destinationURL.path == installedURL.path)
        #expect(FileManager.default.fileExists(atPath: installedURL.appendingPathComponent("SKILL.md").path))
        #expect(
            FileManager.default.fileExists(
                atPath: installedURL
                    .appendingPathComponent("assets", isDirectory: true)
                    .appendingPathComponent("example.txt")
                    .path
            )
        )
    }

    @Test
    func uninstallRejectsSymlinkedCatalogRoot() throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("skill-uninstall-symlink-root-\(UUID().uuidString)", isDirectory: true)
        let physicalRootURL = rootURL.appendingPathComponent("physical", isDirectory: true)
        let catalogRootURL = rootURL.appendingPathComponent("skills", isDirectory: true)
        let skillURL = physicalRootURL.appendingPathComponent("keep-me", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: rootURL)
        }

        try FileManager.default.createDirectory(
            at: skillURL,
            withIntermediateDirectories: true
        )
        try "# Keep Me\nDo not remove this skill."
            .write(
                to: skillURL.appendingPathComponent("SKILL.md"),
                atomically: true,
                encoding: .utf8
            )
        try FileManager.default.createSymbolicLink(
            at: catalogRootURL,
            withDestinationURL: physicalRootURL
        )

        let payload = try PromptSkillMarkdownParser.parse(
            url: catalogRootURL
                .appendingPathComponent("keep-me", isDirectory: true)
                .appendingPathComponent("SKILL.md")
        )
        let skill = PromptSkill(payload: payload)

        #expect(throws: PromptSkillInstallerError.self) {
            try PromptSkillInstaller.uninstall(
                skills: [skill],
                allowedRoots: [catalogRootURL]
            )
        }
        #expect(FileManager.default.fileExists(atPath: skillURL.path))
        #expect(
            FileManager.default.fileExists(
                atPath: skillURL.appendingPathComponent("SKILL.md").path
            )
        )
    }
}
