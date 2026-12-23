//
//  InvalidAgentsManifestTests.swift
//  ZenCODE
//
//  An agents.json that does not decode: the reason a stopped launch prints, and
//  what the setup keeps of the file before rewriting it.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

struct InvalidAgentsManifestTests {
    private static var profileName: String { AgentProfileStore.developerAgentName }

    // MARK: - Startup

    @Test func theStartupTextAddsTheReasonOnlyForAFileThatCannotBeUsed() {
        let url = URL(fileURLWithPath: "/support/agents.json")
        let message = ZenCODESetupRequirement.notConfiguredMessage

        #expect(ZenCODESetupRequirement.notConfiguredText(
            status: .invalidAgents(agentsFileURL: url, message: "the reason")
        ) == "\(message)\nthe reason")
        #expect(ZenCODESetupRequirement.notConfiguredText(
            status: .missingAgents(agentsFileURL: url)
        ) == message)
        #expect(ZenCODESetupRequirement.notConfiguredText(
            status: .ready(settingsFileURL: url)
        ) == message)
    }

    @Test func aSkillWithoutNameMakesTheReasonNameTheProfileAndTheFile() throws {
        try Self.withInvalidManifest { manifestURL, _ in
            let status = ZenInspector.status(ensureBaseFiles: false)
            guard case let .invalidAgents(agentsFileURL, message) = status else {
                Issue.record("Unexpected status: \(status)")
                return
            }
            #expect(agentsFileURL == manifestURL)
            #expect(message.contains("'\(Self.profileName)'"))
            #expect(message.contains(manifestURL.path))

            // The launch ensures the base files first, so it reaches the same
            // reason through another status.
            let text = ZenCODESetupRequirement.notConfiguredText()
            #expect(text.hasPrefix("\(ZenCODESetupRequirement.notConfiguredMessage)\n"))
            #expect(text.contains("'\(Self.profileName)'"))
            #expect(text.contains(manifestURL.path))
        }
    }

    // MARK: - Setup

    @Test func decliningTheRewriteKeepsTheFileAndMakesNoCopy() throws {
        try Self.withInvalidManifest { manifestURL, original in
            var output = ""
            var questions: [String] = []
            var defaults: [Bool] = []
            var outputBeforeTheQuestion = ""

            #expect(throws: AgentProfileStoreError.self) {
                _ = try ZenCODEAgentProfileSetupRunner.loadExistingAgentsIfPresent(
                    at: manifestURL,
                    write: { output += $0 },
                    confirm: { question, defaultValue in
                        questions.append(question)
                        defaults.append(defaultValue)
                        outputBeforeTheQuestion = output
                        return false
                    }
                )
            }

            #expect(questions == ["agents.json is invalid. Rewrite it?"])
            #expect(defaults == [false])
            #expect(outputBeforeTheQuestion.contains("'\(Self.profileName)'"))
            #expect(outputBeforeTheQuestion.contains(manifestURL.path))
            #expect(outputBeforeTheQuestion.hasSuffix(
                "\nRewriting agents.json replaces every agent in it. "
                    + "The current file is kept as \(AgentProfileStore.invalidManifestCopyFilename).\n\n"
            ))
            let manifestData = try Data(contentsOf: manifestURL)
            #expect(manifestData == original)
            #expect(!FileManager.default.fileExists(
                atPath: AgentProfileStore.invalidManifestCopyURL().path
            ))
        }
    }

    @Test func acceptingTheRewriteCopiesTheFileAside() throws {
        try Self.withInvalidManifest { manifestURL, original in
            let copyURL = AgentProfileStore.invalidManifestCopyURL()
            // An earlier copy is replaced.
            try Data("an earlier copy".utf8).write(to: copyURL)
            var output = ""

            let agents = try ZenCODEAgentProfileSetupRunner.loadExistingAgentsIfPresent(
                at: manifestURL,
                write: { output += $0 },
                confirm: { _, _ in true }
            )

            #expect(agents == nil)
            #expect(output.hasSuffix("Kept the previous file: \(copyURL.path)\n"))
            let copiedData = try Data(contentsOf: copyURL)
            #expect(copiedData == original)
            // Only saving the setup replaces agents.json.
            let manifestData = try Data(contentsOf: manifestURL)
            #expect(manifestData == original)
            #if canImport(Darwin) || canImport(Glibc)
            let attributes = try FileManager.default.attributesOfItem(atPath: copyURL.path)
            let permissions = try #require(attributes[.posixPermissions] as? NSNumber)
            #expect(permissions.intValue & 0o777 == 0o600)
            #endif
        }
    }

    @Test func resettingTheConfigurationAlsoRemovesTheCopy() throws {
        try Self.withSupportDirectory {
            #expect(ZenCODESetupRunner.remoteConfigurationURLs()
                .contains(AgentProfileStore.invalidManifestCopyURL()))
        }
    }

    // MARK: - Fixtures

    /// Runs `body` with a UUID-named support directory, removed afterwards.
    private static func withSupportDirectory(_ body: () throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("InvalidAgentsManifestTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try AppStorageDirectory.withSupportDirectoryURL(directory) {
            try body()
        }
    }

    /// ``withSupportDirectory(_:)`` with the default agents saved, except that
    /// one of them has a skill without `name`. `body` receives the URL of
    /// agents.json and the bytes written there.
    private static func withInvalidManifest(
        _ body: (URL, Data) throws -> Void
    ) throws {
        try withSupportDirectory {
            let url = AgentProfileStore.agentsManifestURL()
            let data = try invalidManifestData()
            try data.write(to: url)
            try body(url, data)
        }
    }

    private static func invalidManifestData() throws -> Data {
        let valid = try AgentProfileStore.encodedData(for: AgentProfileStore.defaultProfiles())
        var manifest = try #require(JSONSerialization.jsonObject(with: valid) as? [String: Any])
        var agents = try #require(manifest["agents"] as? [[String: Any]])
        let index = try #require(agents.firstIndex { $0["name"] as? String == profileName })
        // The legacy shape of a skill entry, which has no `name`.
        agents[index]["skills"] = [["id": "0f3a9c"]]
        manifest["agents"] = agents
        return try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
    }
}
