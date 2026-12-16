//
//  AgentCreateSelectorRuleTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 16/12/26.
//

import Foundation
import Testing
@testable import ZenCODERuntime

/// The directory rule that decides the selector of an `agent.create` item, as
/// the root coordinator and the delegated coordinator read it.
struct AgentCreateSelectorRuleTests {
    private static func rootCreateDescriptor() throws -> DirectToolDescriptor {
        try #require(DirectSubAgentRuntime.toolDescriptors.first { $0.name == "agent.create" })
    }

    /// The `description` of every property of an `agents` item, read from the
    /// schema as JSON, so a malformed schema fails here.
    private static func itemDescriptions(
        _ descriptor: DirectToolDescriptor
    ) throws -> [String: String] {
        let object = try JSONSerialization.jsonObject(with: Data(descriptor.inputSchema.utf8))
        let schema = try #require(object as? [String: Any])
        let properties = try #require(schema["properties"] as? [String: Any])
        let agents = try #require(properties["agents"] as? [String: Any])
        let items = try #require(agents["items"] as? [String: Any])
        let itemProperties = try #require(items["properties"] as? [String: [String: Any]])
        return itemProperties.compactMapValues { $0["description"] as? String }
    }

    @Test func rootCoordinatorReadsTheDirectoryRule() throws {
        let descriptor = try Self.rootCreateDescriptor()
        #expect(descriptor.description.contains(DirectSubAgentRuntime.agentCreateSelectorRule))

        let descriptions = try Self.itemDescriptions(descriptor)
        let workingDirectory = try #require(descriptions["workingDirectory"])
        #expect(workingDirectory.hasPrefix(DirectSubAgentRuntime.agentCreateWorkingDirectoryBaseDescription))
        #expect(workingDirectory != DirectSubAgentRuntime.agentCreateWorkingDirectoryBaseDescription)
        #expect(descriptions["coordinator"]?.contains(
            "Always true for an item whose workingDirectory is a different directory"
        ) == true)
    }

    @Test func delegatedCoordinatorReadsRoleDelegationInPlaceOfTheRule() throws {
        let root = try Self.rootCreateDescriptor()
        let descriptor = DirectToolExecutor.descriptor(
            root,
            forRole: nil,
            isDelegatedCoordinator: true
        )
        #expect(!descriptor.description.contains(DirectSubAgentRuntime.agentCreateSelectorRule))
        #expect(descriptor.description.hasPrefix(
            "Creates one or more delegated sub-agents. "
                + DirectToolExecutor.delegatedCoordinatorCreateDescriptionSentence
        ))

        let descriptions = try Self.itemDescriptions(descriptor)
        #expect(descriptions["profile"] == DirectToolExecutor.delegatedCoordinatorProfileDescription)
        #expect(descriptions["model"] == DirectToolExecutor.delegatedCoordinatorModelDescription)
        #expect(descriptions["profileRole"] == DirectToolExecutor.delegatedCoordinatorProfileRoleDescription)
        #expect(descriptions["workingDirectory"] == DirectSubAgentRuntime.agentCreateWorkingDirectoryBaseDescription)
        #expect(descriptions["coordinator"] == DirectToolExecutor.delegatedCoordinatorCoordinatorDescription)
        #expect(try Self.itemDescriptions(root).keys.sorted() == descriptions.keys.sorted())
    }
}
