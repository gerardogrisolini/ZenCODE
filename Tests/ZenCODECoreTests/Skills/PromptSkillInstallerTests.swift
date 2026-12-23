//
//  PromptSkillInstallerTests.swift
//  ZenCODE
//

import Foundation
import Testing
import ZenCODERuntime

@Suite
struct PromptSkillInstallerTests {
    @Test
    func failedReinstallKeepsInstalledVersion() throws {
        try withSandbox { sandbox in
            let installed = try sandbox.install(
                sandbox.makeSkill("v1", files: ["a.txt": "one"])
            ).destinationURL
            let broken = try sandbox.makeSkill("v2", files: ["b.txt": "two"])
            try addSymbolicLink(to: broken)

            #expect(throws: PromptSkillInstallerError.self) {
                try sandbox.install(broken)
            }
            #expect(try entries(of: installed) == ["SKILL.md", "a.txt"])
            #expect(try text(of: "SKILL.md", in: installed).contains("Version v1."))
            #expect(try entries(of: sandbox.rootURL) == [installed.lastPathComponent])
        }
    }

    @Test
    func successfulReinstallReplacesInstalledVersion() throws {
        try withSandbox { sandbox in
            _ = try sandbox.install(
                sandbox.makeSkill("v1", files: ["a.txt": "one"])
            )
            let installed = try sandbox.install(
                sandbox.makeSkill("v2", files: ["b.txt": "two"])
            ).destinationURL

            #expect(try entries(of: installed) == ["SKILL.md", "b.txt"])
            #expect(try text(of: "SKILL.md", in: installed).contains("Version v2."))
            #expect(try entries(of: sandbox.rootURL) == [installed.lastPathComponent])
        }
    }

    @Test
    func installingFromInstalledFolderSpelledDifferentlyLeavesItUntouched() throws {
        try withSandbox { sandbox in
            let first = try sandbox.install(
                sandbox.makeSkill("v1", files: ["a.txt": "one"])
            )
            let installed = first.destinationURL
            let alias = sandbox.url.appendingPathComponent("alias")
            try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: installed)
            var spellings = [alias]
            // Only a case-insensitive volume knows the folder by this name too.
            let shouted = sandbox.rootURL.appendingPathComponent(
                installed.lastPathComponent.uppercased(),
                isDirectory: true
            )
            if FileManager.default.fileExists(atPath: shouted.path) {
                spellings.append(shouted)
            }

            for spelling in spellings {
                let result = try sandbox.install(spelling)

                #expect(result.skill.canonicalName == first.skill.canonicalName)
                #expect(result.skill.sourceDirectoryPath == first.skill.sourceDirectoryPath)
                #expect(try entries(of: installed) == ["SKILL.md", "a.txt"])
                #expect(try entries(of: sandbox.rootURL) == [installed.lastPathComponent])
            }
        }
    }

    @Test
    func installingFromLinkToAnotherSkillFolderCopiesItsContent() throws {
        try withSandbox { sandbox in
            let source = try sandbox.makeSkill("v1", files: ["a.txt": "one"])
            let alias = sandbox.url.appendingPathComponent("alias")
            try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: source)

            let installed = try sandbox.install(alias).destinationURL

            #expect(try entries(of: installed) == ["SKILL.md", "a.txt"])
            #expect(try text(of: "a.txt", in: installed) == "one")
        }
    }

    @Test
    func failedFirstInstallLeavesNothing() throws {
        try withSandbox { sandbox in
            let broken = try sandbox.makeSkill("v1", files: ["a.txt": "one"])
            try addSymbolicLink(to: broken)

            #expect(throws: PromptSkillInstallerError.self) {
                try sandbox.install(broken)
            }
            #expect(try entries(of: sandbox.rootURL) == [])
        }
    }

    @Test
    func uninstallingLinkedSkillRemovesOnlyTheLink() throws {
        try withSandbox { sandbox in
            let target = try sandbox.makeSkill("v1", files: ["a.txt": "one"])
            let link = sandbox.rootURL.appendingPathComponent("linked")
            try FileManager.default.createDirectory(
                at: sandbox.rootURL,
                withIntermediateDirectories: true
            )
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

            let linked = PromptSkillCatalog.discoverSkills(searchRoots: [sandbox.rootURL])
            #expect(linked.map(\.sourceDirectoryPath) == [link.path])
            try PromptSkillInstaller.uninstall(skills: linked, allowedRoots: [sandbox.rootURL])

            #expect(try entries(of: sandbox.rootURL) == [])
            #expect(try entries(of: target) == ["SKILL.md", "a.txt"])
            #expect(try text(of: "SKILL.md", in: target).contains("Version v1."))
            #expect(try text(of: "a.txt", in: target) == "one")

            // A real folder in a linked root goes; the link to the root stays.
            _ = try sandbox.install(target)
            let linkedRoot = sandbox.url.appendingPathComponent("mirror")
            try FileManager.default.createSymbolicLink(
                at: linkedRoot,
                withDestinationURL: sandbox.rootURL
            )
            let installed = PromptSkillCatalog.discoverSkills(searchRoots: [linkedRoot])
            #expect(installed.count == 1)
            try PromptSkillInstaller.uninstall(skills: installed, allowedRoots: [linkedRoot])

            #expect(try entries(of: sandbox.rootURL) == [])
            let linkedRootType = try FileManager.default
                .attributesOfItem(atPath: linkedRoot.path)[.type] as? FileAttributeType
            #expect(linkedRootType == .typeSymbolicLink)
        }
    }

    @Test
    func uninstallRefusesLinkReachedThroughAnotherLinkedFolder() throws {
        try withSandbox { sandbox in
            let target = try sandbox.makeSkill("v1", files: [:])
            let outside = sandbox.url.appendingPathComponent("outside", isDirectory: true)
            for directory in [sandbox.rootURL, outside] {
                try FileManager.default.createDirectory(
                    at: directory,
                    withIntermediateDirectories: true
                )
            }
            try FileManager.default.createSymbolicLink(
                at: sandbox.rootURL.appendingPathComponent("group"),
                withDestinationURL: outside
            )
            try FileManager.default.createSymbolicLink(
                at: outside.appendingPathComponent("x"),
                withDestinationURL: target
            )
            // Not what discovery records: the path is untrusted input.
            let skill = PromptSkill(
                canonicalName: "sample-skill",
                title: "Sample Skill",
                summary: "Sample skill.",
                promptBody: "Instructions.",
                sourceDirectoryPath: sandbox.rootURL.appendingPathComponent("group/x").path,
                sourceHash: "hash"
            )

            #expect {
                try PromptSkillInstaller.uninstall(
                    skills: [skill],
                    allowedRoots: [sandbox.rootURL]
                )
            } throws: { error in
                if case PromptSkillInstallerError.unsafeSkillPath = error {
                    return true
                }
                return false
            }
            #expect(try entries(of: outside) == ["x"])
            #expect(try entries(of: target) == ["SKILL.md"])
        }
    }

    /// One temporary folder holds both the skill sources and the destination
    /// root, so no test reaches the user's catalog.
    private struct Sandbox {
        let url: URL

        var rootURL: URL {
            url.appendingPathComponent("installed", isDirectory: true)
        }

        /// A source folder for one version of the same skill.
        func makeSkill(_ version: String, files: [String: String]) throws -> URL {
            let directory = url.appendingPathComponent(version, isDirectory: true)
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true
            )
            let markdown = """
            ---
            name: sample-skill
            description: Sample skill.
            ---
            Version \(version).
            """
            for (name, content) in files.merging(["SKILL.md": markdown], uniquingKeysWith: { $1 }) {
                try Data(content.utf8).write(to: directory.appendingPathComponent(name))
            }
            return directory
        }

        func install(_ source: URL) throws -> PromptSkillInstallResult {
            try PromptSkillInstaller.install(
                fromLocalURL: source,
                destinationRootURL: rootURL
            )
        }
    }

    private func withSandbox(_ body: (Sandbox) throws -> Void) throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("zencode-skill-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: url)
        }
        try body(Sandbox(url: url))
    }

    /// A link inside a skill folder is what makes its copy fail.
    private func addSymbolicLink(to directory: URL) throws {
        try FileManager.default.createSymbolicLink(
            at: directory.appendingPathComponent("link.md"),
            withDestinationURL: directory.appendingPathComponent("SKILL.md")
        )
    }

    /// Every entry, hidden ones included.
    private func entries(of directory: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
    }

    private func text(of name: String, in directory: URL) throws -> String {
        try String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8)
    }
}
