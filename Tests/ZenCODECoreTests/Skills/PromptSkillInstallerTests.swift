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
