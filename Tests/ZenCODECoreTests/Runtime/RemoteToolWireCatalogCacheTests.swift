//
//  RemoteToolWireCatalogCacheTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
import Testing
@testable import ZenCODERuntime

struct RemoteToolWireCatalogCacheTests {
    private let descriptors = DirectToolCatalog.baseDescriptors

    private func json(_ payloads: [[String: Any]]) throws -> Data {
        try JSONSerialization.data(withJSONObject: payloads, options: [.sortedKeys])
    }

    @Test func cachedPayloadsMatchPayloadsBuiltFromScratch() throws {
        let catalog = RemoteToolWireCatalog.cached(descriptors: descriptors)
        let chat: [[String: Any]] = catalog.bindings.compactMap { binding in
            guard let schema = binding.descriptor.schemaObject else { return nil }
            return ["type": "function", "function": [
                "name": binding.wireName, "description": binding.descriptor.description,
                "parameters": RemoteToolSchemaCompatibility.chatCompletionsFunctionParameters(from: schema),
            ] as [String: Any]]
        }
        let responses: [[String: Any]] = catalog.bindings.compactMap { binding in
            guard let schema = binding.descriptor.schemaObject,
                  let parameters = RemoteToolSchemaCompatibility.responsesFunctionParameters(from: schema)
            else { return nil }
            var payload: [String: Any] = [
                "type": "function", "name": binding.wireName,
                "description": binding.descriptor.description, "parameters": parameters,
            ]
            if binding.descriptor.name == "agent.create" { payload["strict"] = false }
            return payload
        }
        #expect(!chat.isEmpty && responses.contains { $0["strict"] as? Bool == false })
        #expect(try json(catalog.chatCompletionToolPayloads) == json(chat))
        #expect(try json(catalog.responsesToolPayloads) == json(responses))
        let again = RemoteToolWireCatalog.cached(descriptors: descriptors)
        #expect(try json(again.chatCompletionToolPayloads) == json(chat))

        let anthropic = AnthropicSubscriptionGenerationClient.toolSet(for: descriptors, catalog: catalog)
        let fresh = AnthropicSubscriptionGenerationClient.anthropicTools(
            from: RemoteToolWireCatalog(descriptors: descriptors).bindings
        )
        #expect(try json(anthropic.tools) == json(fresh))
    }

    @Test func equalDescriptorsHitAndDifferentDescriptorsMiss() {
        let memo = ToolCatalogMemo<[DirectToolDescriptor], Int>()
        let first = descriptors[0]
        let changed = DirectToolDescriptor(
            name: first.name, description: first.description + " v2", inputSchema: first.inputSchema
        )
        var builds = 0
        #expect(memo.value(for: [first]) { builds += 1; return 1 } == 1)
        #expect(memo.value(for: [descriptors[0]]) { builds += 1; return 2 } == 1)
        #expect(builds == 1)
        #expect(memo.value(for: [changed]) { builds += 1; return 3 } == 3)
        #expect(builds == 2)
    }
}
