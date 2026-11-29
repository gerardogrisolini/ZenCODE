//
//  AgentProfileRoleTests.swift
//  ZenCODE
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

enum AgentProfileRoleTestSupport {
    static var developer: AgentProfile {
        system(.developer)
    }

    static var systemReviewer: AgentProfile {
        system(.reviewer)
    }

    static var systemPlanner: AgentProfile {
        system(.planner)
    }

    /// Custom profile with the reviewer role and an arbitrary name.
    static let customReviewer = AgentProfile(
        id: "BBBBBBBB-0000-0000-0000-000000000001",
        name: "Brutta merda",
        instructions: "Review the requested change.",
        readOnly: true,
        role: .reviewer,
        tools: ["files"]
    )

    /// Custom profile with the planner role and an unrelated name.
    static let pluto = AgentProfile(
        id: "BBBBBBBB-0000-0000-0000-000000000002",
        name: "Pluto",
        role: .planner,
        tools: ["files"]
    )

    static func system(_ role: AgentProfileRole) -> AgentProfile {
        AgentProfileStore.defaultProfiles().first { $0.id == role.rawValue }!
    }

    /// Writes `json` as the `agents.json` of a throwaway directory and loads it.
    static func loadManifest(_ json: String) throws -> [AgentProfile] {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("zencode-agent-roles-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent(AgentProfileStore.manifestFilename)
        try Data(json.utf8).write(to: url)
        return try AgentProfileStore.loadRequiredUnlocked(from: url)
    }

    static func manifest(profile: String) -> String {
        """
        {
          "version": 1,
          "agents": [
            {"id": "developer", "name": "Developer", "role": "developer", "tools": []},
            \(profile)
          ]
        }
        """
    }
}

@Suite
struct AgentProfileRoleTests {
    private typealias Roles = AgentProfileRoleTestSupport
    private typealias ProjectSupport = ProjectAgentSelectionTestSupport

    // MARK: - Strict decoding

    @Test
    func profileWithoutARoleMakesTheManifestInvalid() throws {
        let json = Roles.manifest(profile: #"{"id": "custom", "name": "No Role", "tools": []}"#)

        do {
            _ = try Roles.loadManifest(json)
            Issue.record("A profile without a role must make agents.json invalid.")
        } catch let error as AgentProfileStoreError {
            guard case let .invalidFile(_, underlying) = error else {
                Issue.record("Expected invalidFile, got \(error).")
                return
            }
            #expect(underlying as? AgentProfileRoleDecodingError == .missing(profile: "No Role"))
            let message = try #require(error.errorDescription)
            #expect(message.contains(
                "profile 'No Role' is missing the required \"role\" field (one of: "
                    + "developer, builder, generic, planner, reviewer, reporter, organizer, tester)."
            ))
        }
    }

    @Test
    func unknownBlankOrNonStringRoleMakesTheManifestInvalid() throws {
        let values: [(json: String, value: String?)] = [
            (#""architect""#, "architect"),
            (#""promoter""#, "promoter"),
            (#""minimal""#, "minimal"),
            (#"" Reviewer ""#, " Reviewer "),
            (#""Reviewer""#, "Reviewer"),
            (#""""#, ""),
            ("42", nil),
            ("null", nil),
        ]
        for item in values {
            let json = Roles.manifest(
                profile: #"{"id": "custom", "name": "Custom", "role": \#(item.json), "tools": []}"#
            )
            do {
                _ = try Roles.loadManifest(json)
                Issue.record("role \(item.json) must make agents.json invalid.")
            } catch let error as AgentProfileStoreError {
                guard case let .invalidFile(_, underlying) = error else {
                    Issue.record("Expected invalidFile for role \(item.json), got \(error).")
                    continue
                }
                #expect(
                    underlying as? AgentProfileRoleDecodingError
                        == .invalid(profile: "Custom", value: item.value)
                )
                #expect(error.errorDescription?.contains("has an invalid \"role\" value") == true)
                #expect(error.errorDescription?.contains("one of: developer, builder") == true)
            }
        }
    }

    @Test
    func agentsJSONWithoutRolesIsReportedAsInvalidSoSetupOffersTheRewrite() throws {
        try ProjectSupport.withTemporaryProject { _, _ in
            let url = AgentProfileStore.agentsManifestURL()
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data(#"{"version":1,"agents":[{"id":"x","name":"Developer","tools":[]}]}"#.utf8)
                .write(to: url)

            let status = ZenInspector.status(ensureBaseFiles: false)
            guard case let .invalidAgents(_, message) = status else {
                Issue.record("Expected invalidAgents, got \(status).")
                return
            }
            #expect(status.requiresSetup)
            #expect(message.contains("profile 'Developer' is missing the required \"role\" field"))
        }
    }

    @Test
    func customPlannerForcesReadOnlyCoreToolsAndCustomBuilderGetsFeatureTools() {
        let coreNames = Set(DirectToolCatalog.coreDescriptors.map(\.name))
        let coreReadNames = Set(DirectToolCatalog.coreReadDescriptors.map(\.name))
        let customPlanner = AgentProfile(id: "pluto", name: "Pluto", role: .planner)
        let customBuilder = AgentProfile(id: "forge", name: "Forge", role: .builder, tools: [])
        let namedBuilder = AgentProfile(id: "custom", name: "Builder", role: .developer, tools: [])
        let namedPlanner = AgentProfile(id: "custom", name: "Planner", role: .developer)

        #expect(customPlanner.resolvedAllowedToolNames(coreNames) == coreReadNames)
        #expect(namedPlanner.resolvedAllowedToolNames(coreNames) == coreNames)

        let builderTools = customBuilder.allowedToolNames()
        #expect(AgentProfileStore.featureManagementToolNames.isSubset(of: builderTools))
        #expect(builderTools.contains("feature.scaffold"))
        #expect(namedBuilder.allowedToolNames().isDisjoint(with: AgentProfileStore.featureManagementToolNames))
    }
}
