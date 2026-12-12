//
//  AgentRetiredRoleMigrationTests.swift
//  ZenCODE
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

/// Characterization of the persisted shapes that the retirement of the
/// `organizer` role touches: `agents.json` profiles and the per-project agent
/// selections. Every test works in its own temporary support directory (named
/// with a UUID), scoped with `AppStorageDirectory.withSupportDirectoryURL`.
@Suite
struct AgentRetiredRoleMigrationTests {
    // MARK: - Fixtures

    private static let customOrganizerID = "5C0F7E2A-9B1D-4E3F-8A6C-2D4B6F8A0C1E"

    /// A v1 `agents.json` as written before the role was retired: the system
    /// Organizer with bindings, a default and a skill, a custom profile with
    /// the `organizer` role, and the system Developer.
    private static let legacyAgentsJSON = #"""
    {
      "version": 1,
      "agents": [
        {
          "id": "organizer",
          "name": "Organizer",
          "instructions": "Organizer agent. Old instructions.",
          "symbolName": "person.crop.circle.badge.checkmark",
          "readOnly": false,
          "role": "organizer",
          "tools": ["feature:macOS", "memory", "sub-agents"],
          "skills": [{ "name": "daily-briefing", "title": "Daily briefing" }],
          "modelBindings": [
            {
              "id": "claude:claude-fable-5-2",
              "modelID": "claude-fable-5-2",
              "modelProvider": "Claude Subscription",
              "thinkingSelection": "medium",
              "capability": 9
            },
            {
              "id": "chatgpt:gpt-5",
              "modelID": "gpt-5",
              "modelProvider": "ChatGPT Subscription",
              "capability": 8
            }
          ],
          "defaultModelBindingID": "chatgpt:gpt-5"
        },
        {
          "id": "5C0F7E2A-9B1D-4E3F-8A6C-2D4B6F8A0C1E",
          "name": "Assistant",
          "instructions": "Custom assistant.",
          "symbolName": "star",
          "readOnly": true,
          "role": "organizer",
          "tools": ["memory"],
          "skills": [{ "name": "inbox-triage" }],
          "modelBindings": [
            {
              "id": "chatgpt:gpt-5",
              "modelID": "gpt-5",
              "modelProvider": "ChatGPT Subscription",
              "capability": 7
            }
          ],
          "defaultModelBindingID": "chatgpt:gpt-5"
        },
        {
          "id": "developer",
          "name": "Developer",
          "instructions": "Developer agent.",
          "readOnly": false,
          "role": "developer",
          "tools": ["shell", "files"],
          "skills": []
        }
      ]
    }
    """#

    private static func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("zencode-retired-role-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.standardizedFileURL
    }

    private static func object(_ data: Data) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private static func agentObjects(_ data: Data) throws -> [[String: Any]] {
        try #require(try object(data)["agents"] as? [[String: Any]])
    }

    private static func decodedLegacyManifest() throws -> AgentProfileManifest {
        try JSONDecoder().decode(AgentProfileManifest.self, from: Data(legacyAgentsJSON.utf8))
    }

    /// The source checkout this test file belongs to.
    private static let repositoryRootURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // Storage
        .deletingLastPathComponent() // ZenCODECoreTests
        .deletingLastPathComponent() // Tests
        .deletingLastPathComponent()

    // MARK: - Characterization

    @Test
    func legacyManifestDecodesWithEveryProfileAndTheRetiredRoleAsGeneric() throws {
        let manifest = try Self.decodedLegacyManifest()

        #expect(manifest.version == 1)
        #expect(manifest.agents.map(\.id) == ["organizer", Self.customOrganizerID, "developer"])
        #expect(manifest.agents.map(\.role) == [.generic, .generic, .developer])

        let organizer = manifest.agents[0]
        // Its ID is not its role any more: until the migration rewrites it, the
        // former system Organizer reads as a custom `generic` profile.
        #expect(!organizer.isSystemProfile)
        #expect(organizer.skills.map(\.name) == ["daily-briefing"])
        #expect(organizer.modelBindings.map(\.id) == ["chatgpt:gpt-5", "claude:claude-fable-5-2"])
        #expect(organizer.defaultModelBindingID == "chatgpt:gpt-5")

        let custom = manifest.agents[1]
        #expect(!custom.isSystemProfile)
        #expect(custom.readOnly)
        #expect(custom.skills.map(\.name) == ["inbox-triage"])
    }

    @Test
    func unknownRoleIsStillADecodingError() {
        let json = #"""
        { "version": 1, "agents": [{ "id": "x", "name": "X", "role": "manager", "tools": [] }] }
        """#
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(AgentProfileManifest.self, from: Data(json.utf8))
        }
    }

    @Test
    func encodedManifestKeepsIdentityRolesSkillsBindingsAndKeys() throws {
        let root = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let manifest = try Self.decodedLegacyManifest()

        let data = try AppStorageDirectory.withSupportDirectoryURL(root) {
            try AgentProfileStore.encodedData(for: manifest.agents)
        }
        let agents = try Self.agentObjects(data)
        let byID = Dictionary(uniqueKeysWithValues: agents.map { ($0["id"] as? String ?? "", $0) })

        // Sorted by display name.
        #expect(agents.compactMap { $0["id"] as? String } == [Self.customOrganizerID, "developer", "organizer"])
        #expect(byID["organizer"]?["role"] as? String == "generic")
        #expect(byID[Self.customOrganizerID]?["role"] as? String == "generic")
        #expect(byID["developer"]?["role"] as? String == "developer")

        let fullKeys: Set<String> = [
            "id", "name", "instructions", "symbolName", "readOnly", "role",
            "tools", "skills", "modelBindings", "defaultModelBindingID"
        ]
        let organizer = try #require(byID["organizer"])
        let custom = try #require(byID[Self.customOrganizerID])
        let developer = try #require(byID["developer"])
        #expect(Set(organizer.keys) == fullKeys)
        #expect(Set(custom.keys) == fullKeys)
        #expect(Set(developer.keys) == [
            "id", "name", "instructions", "readOnly", "role", "tools", "skills"
        ])

        #expect((organizer["skills"] as? [[String: Any]])?.compactMap { $0["name"] as? String } == ["daily-briefing"])
        #expect((organizer["modelBindings"] as? [[String: Any]])?.compactMap { $0["id"] as? String }
            == ["chatgpt:gpt-5", "claude:claude-fable-5-2"])
        #expect(organizer["defaultModelBindingID"] as? String == "chatgpt:gpt-5")

        // The encoded manifest decodes back to the same profiles.
        let reloaded = try JSONDecoder().decode(AgentProfileManifest.self, from: data)
        #expect(Set(reloaded.agents) == Set(manifest.agents))
    }

    @Test
    func projectSelectionRoundTripsWithVersionAndWorkspacePath() throws {
        let root = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let workspace = root.appendingPathComponent("Workspace-\(UUID().uuidString)", isDirectory: true)

        let (loaded, url) = try AppStorageDirectory.withSupportDirectoryURL(root) {
            try ProjectAgentSelectionStore.save(
                agentIDs: ["organizer", "developer"],
                workspaceRootURL: workspace
            )
            return (
                ProjectAgentSelectionStore.load(workspaceRootURL: workspace),
                ProjectAgentSelectionStore.manifestURL(workspaceRootURL: workspace)
            )
        }

        #expect(url.path.hasPrefix(root.path + "/projects/"))
        #expect(loaded == ["organizer", "developer"])
        let saved = try Self.object(Data(contentsOf: url))
        #expect(saved["version"] as? Int == ProjectAgentSelectionStore.currentVersion)
        #expect(saved["workspacePath"] as? String == workspace.standardizedFileURL.path)
        #expect(saved["agentIDs"] as? [String] == ["developer", "organizer"])
    }

    // MARK: - Generic

    @Test
    func defaultProfilesContainTheSystemGenericWithThePlatformTools() throws {
        let profiles = AgentProfileStore.defaultProfiles()
        let generic = try #require(profiles.first { $0.id == "generic" })

        #expect(generic.isSystemProfile)
        #expect(generic.role == .generic)
        #expect(generic.name == AgentProfileStore.genericAgentName)
        #expect(generic.symbolName == "sparkles")
        #expect(!generic.readOnly)
        #if os(macOS)
        #expect(generic.tools == ["feature:macOS", "feature:web-tools", "memory", "sub-agents"])
        #else
        #expect(generic.tools == ["feature:web-tools", "memory", "sub-agents"])
        #endif
        #expect(generic.instructions?.hasPrefix("Generic agent. Act as the user's all-round assistant") == true)
        #expect(profiles.count == 7)
        #expect(!profiles.contains { AgentProfileStore.profileReferenceKey($0.id) == "organizer" })
        #expect(AgentProfileStore.recommendedProfile(withID: "Generic")?.id == "generic")
        #expect(AgentProfileStore.recommendedProfile(withID: "organizer") == nil)
        #expect(AgentProfileStore.ambiguousProfileReferences(in: profiles).isEmpty)
    }

    @Test
    func bindingPresetsGrantTheGenericProfileAndHaveNoOrganizerBlock() throws {
        let url = Self.repositoryRootURL.appendingPathComponent(AgentBindingPresets.sourceRelativePath)
        let presets = try AgentBindingPresets(data: Data(contentsOf: url), url: url)

        #expect(!presets.providers.isEmpty)
        for provider in presets.providers {
            #expect(provider.blocksByProfileKey["generic"] != nil, "\(provider.name)")
            #expect(provider.blocksByProfileKey["organizer"] == nil, "\(provider.name)")
        }

        let applied = presets.applying(
            to: AgentProfileStore.defaultProfiles(),
            configuredProviderNames: presets.providers.map(\.name)
        )
        let generic = try #require(applied.first { $0.id == "generic" })
        let presetBindingIDs = Set(
            presets.providers
                .compactMap { $0.blocksByProfileKey["generic"] }
                .flatMap(\.modelBindings)
                .map(\.id)
        )
        #expect(!generic.modelBindings.isEmpty)
        #expect(Set(generic.modelBindings.map(\.id)).isSubset(of: presetBindingIDs))
    }

    // MARK: - Migration

    /// Writes `data` as the `agents.json` of `root`.
    private static func writeAgents(_ data: Data, in root: URL) throws -> URL {
        let url = root.appendingPathComponent(AgentProfileStore.manifestFilename)
        try data.write(to: url)
        return url
    }

    /// The legacy fixture with an unknown key and a legacy model key added to
    /// the system Organizer, to show that the migration keeps them.
    private static func legacyAgentsDataWithExtraKeys() throws -> Data {
        var manifest = try object(Data(legacyAgentsJSON.utf8))
        var agents = try #require(manifest["agents"] as? [[String: Any]])
        agents[0]["futureKey"] = ["kept": true]
        agents[0]["defaultModelID"] = "gpt-5"
        manifest["agents"] = agents
        return try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
    }

    private static func migrate(
        _ root: URL,
        warnings: inout [String]
    ) throws -> AgentRetiredRoleMigration.Report {
        var collected: [String] = []
        let report = try AgentRetiredRoleMigration.migrateIfNeeded(
            supportDirectoryURL: root,
            warningSink: { collected.append($0) }
        )
        warnings += collected
        return report
    }

    @Test
    func systemOrganizerBecomesGenericKeepingBindingsDefaultSkillsAndOtherKeys() throws {
        let root = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let agentsURL = try Self.writeAgents(Self.legacyAgentsDataWithExtraKeys(), in: root)
        let original = try Self.agentObjects(Data(contentsOf: agentsURL))

        var warnings: [String] = []
        let report = try Self.migrate(root, warnings: &warnings)

        #expect(report.migratedFilenames == ["agents.json"])
        let migrated = try Self.agentObjects(Data(contentsOf: agentsURL))
        #expect(migrated.count == 3)

        // The system Organizer, replaced in place by the recommended Generic.
        let generic = migrated[0]
        let recommended = try #require(AgentProfileStore.recommendedProfile(withID: "generic"))
        #expect(generic["id"] as? String == "generic")
        #expect(generic["name"] as? String == "Generic")
        #expect(generic["instructions"] as? String == recommended.instructions)
        #expect(generic["symbolName"] as? String == "sparkles")
        #expect(generic["readOnly"] as? Bool == false)
        #expect(generic["role"] as? String == "generic")
        #expect(generic["tools"] as? [String] == AgentProfileStore.genericToolNames)
        for key in ["skills", "modelBindings", "defaultModelBindingID", "futureKey", "defaultModelID"] {
            let before = try #require(original[0][key])
            let after = try #require(generic[key])
            #expect(NSDictionary(dictionary: [key: before]).isEqual(to: [key: after]), "\(key)")
        }

        // The custom profile: only the role changes.
        var custom = migrated[1]
        #expect(custom["role"] as? String == "generic")
        custom["role"] = "organizer"
        #expect(NSDictionary(dictionary: custom).isEqual(to: original[1]))

        // The Developer is untouched.
        #expect(NSDictionary(dictionary: migrated[2]).isEqual(to: original[2]))

        #expect(warnings.count == 1)
        let warning = try #require(warnings.first)
        #expect(warning.contains("The Organizer agent was replaced by the new Generic agent (id 'generic')"))
        #expect(warning.contains("Custom profiles with the retired 'organizer' role now have the 'generic' role: Assistant."))
        #expect(warning.contains("The global memory at \(root.path)/memory/global/memory.graph.json is no longer read"))
        #expect(warning.hasSuffix("Update any --agent Organizer reference (crontab, scripts) to --agent Generic."))
        #expect(report.warnings == warnings)

        // The result loads as a valid manifest.
        let profiles = try AppStorageDirectory.withSupportDirectoryURL(root) {
            try AgentProfileStore.loadRequired()
        }
        let loadedGeneric = try #require(profiles.first { $0.id == "generic" })
        #expect(loadedGeneric.isSystemProfile)
        #expect(loadedGeneric.skills.map(\.name) == ["daily-briefing"])
        #expect(loadedGeneric.modelBindings.map(\.id) == ["chatgpt:gpt-5", "claude:claude-fable-5-2"])
        #expect(loadedGeneric.defaultModelBindingID == "chatgpt:gpt-5")
        let loadedCustom = try #require(profiles.first { $0.id == Self.customOrganizerID })
        #expect(loadedCustom.role == .generic)
        #expect(loadedCustom.readOnly)
        #expect(loadedCustom.skills.map(\.name) == ["inbox-triage"])
        #expect(loadedCustom.modelBindings.map(\.id) == ["chatgpt:gpt-5"])
    }

    @Test(arguments: [
        #"{ "id": "generic", "name": "Helper", "role": "developer", "tools": [] }"#,
        #"{ "id": "8E2D4C6A-1B3F-4A5E-9C7D-0F2B4D6E8A1C", "name": "Generic", "role": "reviewer", "tools": [] }"#
    ])
    func systemOrganizerIsRemovedWhenAGenericProfileExists(existing: String) throws {
        let root = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let json = Self.legacyAgentsJSON.replacingOccurrences(
            of: #"  "agents": ["#,
            with: "  \"agents\": [\n    \(existing),"
        )
        let agentsURL = try Self.writeAgents(Data(json.utf8), in: root)
        let original = try Self.agentObjects(Data(contentsOf: agentsURL))
        #expect(original.count == 4)

        var warnings: [String] = []
        let report = try Self.migrate(root, warnings: &warnings)

        #expect(report.migratedFilenames == ["agents.json"])
        let migrated = try Self.agentObjects(Data(contentsOf: agentsURL))
        #expect(migrated.compactMap { $0["id"] as? String } == [
            original[0]["id"] as? String ?? "", Self.customOrganizerID, "developer"
        ])
        #expect(NSDictionary(dictionary: migrated[0]).isEqual(to: original[0]))
        #expect(migrated[1]["role"] as? String == "generic")
        let warning = try #require(warnings.first)
        #expect(warning.hasPrefix("The Organizer agent was removed: a 'generic' profile already exists and was kept."))
        #expect(!warning.contains("was replaced"))

        let profiles = try AppStorageDirectory.withSupportDirectoryURL(root) {
            try AgentProfileStore.loadRequired()
        }
        #expect(profiles.count == 3)
    }

    @Test
    func secondRunChangesNothingAndWarnsNothing() throws {
        let root = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let agentsURL = try Self.writeAgents(Data(Self.legacyAgentsJSON.utf8), in: root)

        var warnings: [String] = []
        _ = try Self.migrate(root, warnings: &warnings)
        let migratedData = try Data(contentsOf: agentsURL)
        #expect(warnings.count == 1)

        warnings = []
        let second = try Self.migrate(root, warnings: &warnings)
        #expect(second == .unchanged)
        #expect(warnings.isEmpty)
        #expect(try Data(contentsOf: agentsURL) == migratedData)
        #expect(AgentRetiredRoleMigration.migratedAgentsData(migratedData) == nil)
    }

    @Test
    func projectSelectionsNamingTheOrganizerNameGenericWithoutDuplicates() throws {
        let root = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try Self.writeAgents(Data(Self.legacyAgentsJSON.utf8), in: root)
        let organizerAndDeveloper = root.appendingPathComponent("Alpha-\(UUID().uuidString)", isDirectory: true)
        let organizerAndGeneric = root.appendingPathComponent("Beta-\(UUID().uuidString)", isDirectory: true)
        let developerOnly = root.appendingPathComponent("Gamma-\(UUID().uuidString)", isDirectory: true)
        let urls = try AppStorageDirectory.withSupportDirectoryURL(root) {
            try ProjectAgentSelectionStore.save(agentIDs: ["Organizer", "developer"], workspaceRootURL: organizerAndDeveloper)
            try ProjectAgentSelectionStore.save(agentIDs: ["organizer", "generic"], workspaceRootURL: organizerAndGeneric)
            try ProjectAgentSelectionStore.save(agentIDs: ["developer"], workspaceRootURL: developerOnly)
            return [organizerAndDeveloper, organizerAndGeneric, developerOnly].map {
                ProjectAgentSelectionStore.manifestURL(workspaceRootURL: $0)
            }
        }
        let untouchedData = try Data(contentsOf: urls[2])

        var warnings: [String] = []
        let report = try Self.migrate(root, warnings: &warnings)

        #expect(Set(report.migratedProjectSelectionURLs.map(\.path)) == Set(urls[0...1].map(\.path)))
        let first = try Self.object(Data(contentsOf: urls[0]))
        #expect(first["agentIDs"] as? [String] == ["developer", "generic"])
        #expect(first["workspacePath"] as? String == organizerAndDeveloper.standardizedFileURL.path)
        #expect(first["version"] as? Int == ProjectAgentSelectionStore.currentVersion)
        let second = try Self.object(Data(contentsOf: urls[1]))
        #expect(second["agentIDs"] as? [String] == ["generic"])
        #expect(second["workspacePath"] as? String == organizerAndGeneric.standardizedFileURL.path)
        #expect(try Data(contentsOf: urls[2]) == untouchedData)

        let loaded = AppStorageDirectory.withSupportDirectoryURL(root) {
            ProjectAgentSelectionStore.load(workspaceRootURL: organizerAndDeveloper)
        }
        #expect(loaded == ["generic", "developer"])
    }

    @Test
    func manifestWithoutTheRetiredRoleIsNotTouched() throws {
        let root = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let json = Self.legacyAgentsJSON.replacingOccurrences(of: #""role": "organizer""#, with: #""role": "developer""#)
        let agentsURL = try Self.writeAgents(Data(json.utf8), in: root)
        let workspace = root.appendingPathComponent("Delta-\(UUID().uuidString)", isDirectory: true)
        let selectionURL = try AppStorageDirectory.withSupportDirectoryURL(root) {
            try ProjectAgentSelectionStore.save(agentIDs: ["organizer"], workspaceRootURL: workspace)
            return ProjectAgentSelectionStore.manifestURL(workspaceRootURL: workspace)
        }
        let selectionData = try Data(contentsOf: selectionURL)

        var warnings: [String] = []
        let report = try Self.migrate(root, warnings: &warnings)

        #expect(report == .unchanged)
        #expect(warnings.isEmpty)
        #expect(try Data(contentsOf: agentsURL) == Data(json.utf8))
        #expect(try Data(contentsOf: selectionURL) == selectionData)
        #expect(AgentRetiredRoleMigration.migratedAgentsData(Data(#"{"version": 2, "agents": []}"#.utf8)) == nil)
        #expect(AgentRetiredRoleMigration.migratedAgentsData(Data("[]".utf8)) == nil)
    }

    @Test
    func missingManifestCreatesNoDirectoryAndNoLock() throws {
        let root = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let support = root.appendingPathComponent("support", isDirectory: true)

        var warnings: [String] = []
        let report = try Self.migrate(support, warnings: &warnings)

        #expect(report == .unchanged)
        #expect(warnings.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: support.path))
    }

    // MARK: - Saved sessions

    @Test
    func savedOrganizerSessionsResolveToGenericOnlyOnceTheOrganizerIsGone() throws {
        let generic = try #require(AgentProfileStore.defaultProfiles().first { $0.id == "generic" })
        let developer = try #require(AgentProfileStore.defaultProfiles().first { $0.id == "developer" })
        let organizer = AgentProfile(id: "organizer", name: "Organizer", role: .generic)

        #expect(AgentProfileStore.retiredProfileReplacement(forSavedAgentID: "organizer", in: [developer, generic]) == generic)
        #expect(AgentProfileStore.retiredProfileReplacement(forSavedAgentID: "Organizer", in: [developer, generic]) == generic)
        #expect(AgentProfileStore.retiredProfileReplacement(forSavedAgentID: "organizer", in: [developer]) == nil)
        #expect(AgentProfileStore.retiredProfileReplacement(forSavedAgentID: "organizer", in: [organizer, generic]) == nil)
        #expect(AgentProfileStore.retiredProfileReplacement(forSavedAgentID: "developer", in: [generic]) == nil)
        #expect(AgentProfileStore.retiredProfileReplacement(forSavedAgentID: nil, in: [generic]) == nil)
    }
}
