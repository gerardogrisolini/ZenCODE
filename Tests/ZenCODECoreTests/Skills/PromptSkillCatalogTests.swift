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
        let linkedRoot = sandbox.appendingPathComponent("mirror")
        try FileManager.default.createSymbolicLink(at: linkedRoot, withDestinationURL: root)

        let report = PromptSkillCatalog.discover(searchRoots: [root, linkedRoot])

        #expect(report.skills.map(\.canonicalName) == ["dup", "inner", "pdf"])
        #expect(report.skills.first?.sourceDirectoryPath == root.appendingPathComponent("dup").path)

        let path = { (name: String) in root.appendingPathComponent(name).path }
        #expect(report.issues == [
            PromptSkillCatalogIssue(path: linkedRoot.path, reason: .symbolicLink),
            PromptSkillCatalogIssue(
                path: path("alpha/SKILL.md"),
                reason: .duplicate(usedPath: path("dup/SKILL.md"))
            ),
            PromptSkillCatalogIssue(
                path: path("broken/SKILL.md"),
                reason: .unreadable("The file SKILL.md has invalid front matter.")
            ),
            PromptSkillCatalogIssue(path: path("linked"), reason: .symbolicLink),
            PromptSkillCatalogIssue(
                path: path("zeta/SKILL.md"),
                reason: .duplicate(usedPath: path("dup/SKILL.md"))
            )
        ])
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
                PromptSkillCatalogIssue(path: "/skills/linked", reason: .symbolicLink)
            ]
        )
        let notLoaded = """
        Skills not loaded:
        - /skills/broken/SKILL.md: The file SKILL.md has invalid front matter.
        - /skills/old/SKILL.md: same skill as /skills/pdf/SKILL.md, which is the one used.
        - /skills/linked: symbolic links are not followed.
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
