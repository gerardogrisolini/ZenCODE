//
//  PromptSkillCatalogTests.swift
//  ZenCODE
//

import Foundation
import Testing
@testable import ZenCODECore
import ZenCODERuntime

@Suite
struct PromptSkillCatalogTests {
    @Test
    func discoveryKeepsOneSkillPerNameAndReportsWhatItLeavesOut() throws {
        // Explicit roots in a folder of its own, so the user's catalog is
        // never read.
        let sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("zencode-skill-catalog-\(UUID().uuidString)", isDirectory: true)
            .standardizedFileURL
        defer {
            try? FileManager.default.removeItem(at: sandbox)
        }
        let root = sandbox.appendingPathComponent("skills", isDirectory: true)

        try writeSkill("pdf", in: root.appendingPathComponent("pdf"))
        try writeSkill("review", in: root.appendingPathComponent("pdf/examples/x"))
        // `dup` is the folder an install writes to, though not the first one.
        for folder in ["zeta", "alpha", "dup"] {
            try writeSkill("dup", in: root.appendingPathComponent(folder))
        }
        try writeSkill("inner", in: root.appendingPathComponent("group/inner"))
        try writeSkillFile(
            "---\nname: broken\nInstructions.",
            in: root.appendingPathComponent("broken")
        )
        let outside = sandbox.appendingPathComponent("outside")
        try writeSkill("outside", in: outside)
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("linked"),
            withDestinationURL: outside
        )
        // A linked folder that is not a skill, though one is below it.
        let loose = sandbox.appendingPathComponent("loose")
        try writeSkill("nested", in: loose.appendingPathComponent("nested"))
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("notes"),
            withDestinationURL: loose
        )
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("missing"),
            withDestinationURL: sandbox.appendingPathComponent("nowhere")
        )
        let linkedRoot = sandbox.appendingPathComponent("mirror")
        try FileManager.default.createSymbolicLink(at: linkedRoot, withDestinationURL: root)

        let report = PromptSkillCatalog.discover(searchRoots: [root])

        let path = { (name: String) in root.appendingPathComponent(name).path }
        #expect(report.skills.map(\.canonicalName) == ["dup", "inner", "outside", "pdf"])
        #expect(
            report.skills.map(\.sourceDirectoryPath)
                == ["dup", "group/inner", "linked", "pdf"].map(path)
        )
        #expect(report.issues == [
            PromptSkillCatalogIssue(
                path: path("alpha/SKILL.md"),
                reason: .duplicate(usedPath: path("dup/SKILL.md"))
            ),
            PromptSkillCatalogIssue(
                path: path("broken/SKILL.md"),
                reason: .unreadable("The file SKILL.md has invalid front matter.")
            ),
            PromptSkillCatalogIssue(path: path("missing"), reason: .brokenSymbolicLink),
            PromptSkillCatalogIssue(path: path("notes"), reason: .symbolicLink),
            PromptSkillCatalogIssue(
                path: path("zeta/SKILL.md"),
                reason: .duplicate(usedPath: path("dup/SKILL.md"))
            )
        ])

        // A linked search root is read, spelled as it was given.
        let linkedReport = PromptSkillCatalog.discover(searchRoots: [linkedRoot])
        #expect(linkedReport.skills.map(\.canonicalName) == report.skills.map(\.canonicalName))
        #expect(
            linkedReport.skills.map(\.sourceDirectoryPath)
                == ["dup", "group/inner", "linked", "pdf"].map {
                    linkedRoot.appendingPathComponent($0).path
                }
        )
    }

    @Test
    func linkedSkillResourcesAreReadThroughTheLink() async throws {
        let sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("zencode-skill-catalog-\(UUID().uuidString)", isDirectory: true)
            .standardizedFileURL
        defer {
            try? FileManager.default.removeItem(at: sandbox)
        }
        let root = sandbox.appendingPathComponent("skills", isDirectory: true)
        let outside = sandbox.appendingPathComponent("outside", isDirectory: true)
        try writeSkill("outside", in: outside)
        let references = outside.appendingPathComponent("references", isDirectory: true)
        try FileManager.default.createDirectory(at: references, withIntermediateDirectories: true)
        try Data("Linked guide.".utf8).write(to: references.appendingPathComponent("guide.md"))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("linked"),
            withDestinationURL: outside
        )

        let provider = PromptSkillSessionProvider(
            skills: PromptSkillCatalog.discoverSkills(searchRoots: [root])
        )
        let page = try await provider.execute(
            toolCall: AgentToolCall(
                id: "read",
                name: "skills.read",
                argumentsJSON: #"{"identifier":"outside","resource":"references/guide.md"}"#
            )
        )

        #expect(page.contains("Linked guide."))
    }

    @Test
    func acpSkillsCatalogListsTheIssuesBeforeTheUsageLine() {
        let skill = PromptSkill(
            canonicalName: "pdf",
            title: "Pdf",
            summary: "Sample skill.",
            promptBody: "Instructions.",
            sourceHash: "hash"
        )
        let catalog = """
        Selected skills: none
        Installed prompt skills:
          1. Pdf (pdf)
        """
        let usage = "Usage: /skills [all|none|skill-name|skill-number"
            + "|install <github-url|local-path>|uninstall|<github-url|local-path>]"

        #expect(
            ZenCODEACPBridge.skillsCatalogText(available: [skill], selected: [])
                == "\(catalog)\n\(usage)"
        )
        #expect(
            ZenCODEACPBridge.skillsCatalogText(
                available: [skill],
                selected: [],
                notInstalled: ["ghost"]
            ) == "\(catalog)\nSkills not installed: ghost\n\(usage)"
        )

        let text = ZenCODEACPBridge.skillsCatalogText(
            available: [skill],
            selected: [],
            issues: [
                PromptSkillCatalogIssue(
                    path: "/skills/broken/SKILL.md",
                    reason: .unreadable("The file SKILL.md has invalid front matter.")
                ),
                PromptSkillCatalogIssue(
                    path: "/skills/old/SKILL.md",
                    reason: .duplicate(usedPath: "/skills/pdf/SKILL.md")
                ),
                PromptSkillCatalogIssue(path: "/skills/linked", reason: .symbolicLink),
                PromptSkillCatalogIssue(path: "/skills/missing", reason: .brokenSymbolicLink)
            ]
        )
        let notLoaded = """
        Skills not loaded:
        - /skills/broken/SKILL.md: The file SKILL.md has invalid front matter.
        - /skills/old/SKILL.md: same skill as /skills/pdf/SKILL.md, which is the one used.
        - /skills/linked: symbolic link to a folder without a SKILL.md, which is not searched.
        - /skills/missing: broken symbolic link.
        """
        #expect(text == "\(catalog)\n\(notLoaded)\n\(usage)")
    }

    /// Writes the `SKILL.md` of a skill named `name` in `directory`.
    private func writeSkill(_ name: String, in directory: URL) throws {
        try writeSkillFile(
            """
            ---
            name: \(name)
            description: Sample skill.
            ---
            Instructions.
            """,
            in: directory
        )
    }

    private func writeSkillFile(_ markdown: String, in directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(markdown.utf8).write(to: directory.appendingPathComponent("SKILL.md"))
    }
}
