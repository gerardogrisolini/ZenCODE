//
//  ZenCODEACPBridge+Parsing.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import FeatureMCPBridgeKit
import Foundation
import ToolCore
import ZenCODERuntime

extension ZenCODEACPBridge {
    public struct ACPMCPServerDefinition: Sendable {
        public let name: String
        public let type: String
        public let configuration: MCPServerConfiguration

        public init(
            name: String,
            type: String,
            configuration: MCPServerConfiguration
        ) {
            self.name = name
            self.type = type
            self.configuration = configuration
        }
    }

    public static func runtimeHistory(from value: Any?) -> [AgentRuntimeMessage] {
        guard let messages = value as? [[String: Any]] else {
            return []
        }

        return messages.compactMap { object in
            let rawRole = (object["role"] as? String ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            let content = RemoteGenerationClient.contentString(from: object["content"])?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let toolCalls = RemoteGenerationClient.runtimeToolCalls(from: object)
            let reasoningContent = RemoteGenerationClient.stringValue(object["reasoning_content"])?
                .nilIfBlank
            let reasoningItemsJSON = RemoteGenerationClient.stringValue(object["reasoning_items"])?
                .nilIfBlank
            let thinkingBlocksJSON = RemoteGenerationClient.stringValue(object["thinking_blocks"])?
                .nilIfBlank
            let anthropicContentBlocksJSON: String?
            if let serialized = RemoteGenerationClient
                .stringValue(object["anthropic_content_blocks"])?.nilIfBlank {
                anthropicContentBlocksJSON = serialized
            } else if let blocks = AnthropicMessagesWireCodec
                .decodedBlocks(object["anthropic_content_blocks"]), !blocks.isEmpty {
                anthropicContentBlocksJSON = AnthropicMessagesWireCodec.jsonString(blocks)
            } else {
                anthropicContentBlocksJSON = nil
            }
            guard let role = AgentRuntimeMessage.Role(rawValue: rawRole),
                  !content.isEmpty
                    || reasoningContent != nil
                    || reasoningItemsJSON != nil
                    || thinkingBlocksJSON != nil
                    || anthropicContentBlocksJSON != nil
                    || !toolCalls.isEmpty else {
                return nil
            }
            return AgentRuntimeMessage(
                role: role,
                content: content,
                reasoningContent: reasoningContent,
                reasoningItemsJSON: reasoningItemsJSON,
                thinkingBlocksJSON: thinkingBlocksJSON,
                anthropicContentBlocksJSON: anthropicContentBlocksJSON,
                providerResponseID: RemoteGenerationClient.stringValue(object["response_id"])?.nilIfBlank
                    ?? RemoteGenerationClient.stringValue(object["provider_response_id"])?.nilIfBlank,
                toolCalls: toolCalls,
                toolCallID: RemoteGenerationClient.stringValue(object["tool_call_id"])?.nilIfBlank,
                toolName: RemoteGenerationClient.stringValue(object["name"])?.nilIfBlank,
                toolResultIsError: object["is_error"] as? Bool
            )
        }
    }

    public static func workingDirectory(from params: [String: Any]) -> String? {
        stringValue(from: params, keys: [
            "cwd",
            "workingDirectory",
            "working_directory",
            "workspace",
            "workspacePath",
            "workspace_path"
        ])
    }

    public static func mcpServerDefinitions(from params: [String: Any]) -> [ACPMCPServerDefinition] {
        mcpServerEntries(from: params).compactMap { fallbackName, value in
            guard let object = value as? [String: Any] else {
                return nil
            }
            return mcpServerDefinition(from: object, fallbackName: fallbackName)
        }
    }

    /// `true` when `params` carry a list of MCP servers (`mcpServers`, an
    /// array or an object of servers, even an empty one): the list a restore
    /// of a live session applies. A missing or `null` value is no list.
    static func providesMCPServerList(_ params: [String: Any]) -> Bool {
        guard let value = mcpServerValue(from: params) else {
            return false
        }
        return value is [Any] || value is [String: Any]
    }

    public static func allowedToolNames(from params: [String: Any]) -> Set<String>? {
        for key in allowedToolParameterKeys {
            if let names = allowedToolNames(from: params[key]) {
                return names
            }
        }

        if let config = params["config"] as? [String: Any],
           let names = allowedToolNames(from: config) {
            return names
        }

        return nil
    }

    public static func allowedToolNames(from value: Any?) -> Set<String>? {
        if let names = value as? [String] {
            return expandedAllowedToolNames(from: names)
        }

        if let values = value as? [Any] {
            return expandedAllowedToolNames(
                from: values.compactMap(allowedToolName)
            )
        }

        if let object = value as? [String: Any] {
            for key in allowedToolParameterKeys + ["names", "enabled", "items"] {
                if let names = allowedToolNames(from: object[key]) {
                    return names
                }
            }
            if let name = allowedToolName(object) {
                return expandedAllowedToolNames(from: [name])
            }
            return nil
        }

        return nil
    }

    public static func thinkingSelection(from value: Any?) -> AgentThinkingSelection? {
        guard let rawValue = (value as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased(),
            !rawValue.isEmpty else {
            return nil
        }
        return AgentThinkingSelection(rawValue: rawValue)
    }

    private static func stringValue(
        from params: [String: Any],
        keys: [String]
    ) -> String? {
        for key in keys {
            if let value = (params[key] as? String)?.nilIfBlank {
                return value
            }
        }
        return nil
    }

    private static func mcpServerValue(from params: [String: Any]) -> Any? {
        for key in ["mcpServers", "mcp_servers"] {
            if let value = params[key] {
                return value
            }
        }
        if let config = params["config"] as? [String: Any] {
            for key in ["mcpServers", "mcp_servers"] {
                if let value = config[key] {
                    return value
                }
            }
        }
        return nil
    }

    private static func mcpServerEntries(from params: [String: Any]) -> [(String?, Any)] {
        guard let value = mcpServerValue(from: params) else {
            return []
        }
        if let values = value as? [Any] {
            return values.map { (nil, $0) }
        }
        guard let object = value as? [String: Any] else {
            return []
        }
        if mcpServerObjectLooksLikeDefinition(object) {
            return [(nil, object)]
        }
        return object.keys.sorted().compactMap { key in
            guard let value = object[key] else {
                return nil
            }
            return (key, value)
        }
    }

    private static func mcpServerObjectLooksLikeDefinition(_ object: [String: Any]) -> Bool {
        stringValue(
            from: object,
            keys: [
                "command",
                "executable",
                "executablePath",
                "executable_path",
                "url",
                "endpoint",
                "endpointURL",
                "endpoint_url"
            ]
        ) != nil
    }

    private static func stringArrayValue(
        from params: [String: Any],
        keys: [String]
    ) -> [String] {
        for key in keys {
            if let strings = params[key] as? [String] {
                return strings
            }
            if let values = params[key] as? [Any] {
                return values.compactMap { value in
                    (value as? String)?.nilIfBlank
                }
            }
        }
        return []
    }

    private static func mcpServerDefinition(
        from object: [String: Any],
        fallbackName: String? = nil
    ) -> ACPMCPServerDefinition? {
        let rawType = stringValue(from: object, keys: ["type", "transport"])?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let type = rawType
            ?? (stringValue(from: object, keys: ["url", "endpoint", "endpointURL", "endpoint_url"]) == nil
                ? "stdio"
                : "http")
        let name = stringValue(from: object, keys: ["name", "id", "title"])
            ?? fallbackName?.nilIfBlank
            ?? fallbackMCPServerName(from: object, type: type)
        let protocolVersion = stringValue(
            from: object,
            keys: ["protocolVersion", "protocol_version", "preferredProtocolVersion", "preferred_protocol_version"]
        )

        switch type {
        case "stdio":
            guard let command = stringValue(
                from: object,
                keys: ["command", "executable", "executablePath", "executable_path"]
            ) else {
                return nil
            }
            let arguments = stringArrayValue(from: object, keys: ["args", "arguments"])
            let environment = stringMap(from: object, keys: ["env", "environment"])
            let configuration = MCPServerConfiguration(
                executablePath: command,
                arguments: arguments,
                environment: environment,
                preferredProtocolVersion: protocolVersion ?? "2024-11-05"
            )
            return ACPMCPServerDefinition(
                name: name,
                type: type,
                configuration: configuration
            )
        case "http":
            guard let rawURL = stringValue(
                from: object,
                keys: ["url", "endpoint", "endpointURL", "endpoint_url"]
            ),
                  let endpointURL = URL(string: rawURL) else {
                return nil
            }
            let configuration = MCPServerConfiguration(
                executablePath: "",
                arguments: [],
                environment: [:],
                endpointURL: endpointURL,
                httpHeaders: stringMap(from: object, keys: ["headers", "httpHeaders", "http_headers"]),
                preferredProtocolVersion: protocolVersion ?? "2025-03-26"
            )
            return ACPMCPServerDefinition(
                name: name,
                type: type,
                configuration: configuration
            )
        default:
            return nil
        }
    }

    private static func fallbackMCPServerName(
        from object: [String: Any],
        type: String
    ) -> String {
        if let rawURL = stringValue(
            from: object,
            keys: ["url", "endpoint", "endpointURL", "endpoint_url"]
        ),
           let host = URL(string: rawURL)?.host?.nilIfBlank {
            return host
        }
        if let command = stringValue(
            from: object,
            keys: ["command", "executable", "executablePath", "executable_path"]
        ) {
            return URL(fileURLWithPath: command).deletingPathExtension().lastPathComponent
        }
        return type == "http" ? "mcp-http" : "mcp-stdio"
    }

    private static func stringMap(
        from object: [String: Any],
        keys: [String]
    ) -> [String: String] {
        for key in keys {
            if let map = object[key] as? [String: Any] {
                return map.reduce(into: [String: String]()) { result, pair in
                    if let value = pair.value as? String {
                        result[pair.key] = value
                    }
                }
            }
            if let values = object[key] as? [Any] {
                return values.reduce(into: [String: String]()) { result, value in
                    guard let item = value as? [String: Any],
                          let name = stringValue(from: item, keys: ["name", "key"]) else {
                        return
                    }
                    result[name] = (item["value"] as? String) ?? ""
                }
            }
        }
        return [:]
    }

    private static let allowedToolParameterKeys = [
        "allowedTools",
        "allowed_tools",
        "toolNames",
        "tool_names",
        "enabledTools",
        "enabled_tools",
        "tools"
    ]

    private static func allowedToolName(_ value: Any) -> String? {
        if let string = value as? String {
            return string.trimmingCharacters(in: .whitespacesAndNewlines).nilIfBlank
        }

        guard let object = value as? [String: Any] else {
            return nil
        }

        return stringValue(from: object, keys: [
            "name",
            "tool",
            "toolName",
            "tool_name",
            "id",
            "value"
        ])
    }

    private static func expandedAllowedToolNames(from rawNames: [String]) -> Set<String> {
        let names = rawNames
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !names.isEmpty else {
            return []
        }

        let items = TerminalToolSelectionCatalog.items(featureStatuses: [])
        var selectedKeys = Set<String>()
        var allowedToolNames = Set<String>()
        for name in names {
            if name.contains(".") {
                allowedToolNames.insert(name)
                continue
            }

            let matchingKeys = TerminalToolSelectionCatalog.selectionKeys(
                for: name,
                items: items
            )
            if matchingKeys.isEmpty {
                allowedToolNames.insert(name)
            } else {
                selectedKeys.formUnion(matchingKeys)
            }
        }

        allowedToolNames.formUnion(
            TerminalToolSelectionCatalog.allowedToolNames(
                for: selectedKeys,
                items: items
            )
        )
        return allowedToolNames
    }

    public func resolvedPromptSections(
        providedSystemPrompt: String?,
        cwd: String,
        allowedToolNames: Set<String>?,
        selectedAgent: AgentProfile? = nil
    ) -> SystemPromptSections {
        AgentCoreAppSessionFactory.resolvedPromptSections(
            providedSystemPrompt: providedSystemPrompt,
            cwd: cwd,
            selectedAgent: selectedAgent ?? configuration.selectedAgent,
            allowedToolNames: allowedToolNames
        )
    }

    /// The prompt skills `selectedAgent` (or the launch agent) declares,
    /// discovered afresh on every call so a skill installed or removed
    /// meanwhile is picked up. The derivation is the chat controller's.
    public func selectedAgentSkills(
        for selectedAgent: AgentProfile? = nil
    ) -> [PromptSkill] {
        guard let selectedAgent = selectedAgent ?? configuration.selectedAgent,
              !selectedAgent.skills.isEmpty else {
            return []
        }

        let availableSkills = PromptSkillCatalog.discoverSkills(
            searchRoots: PromptSkillCatalog.appCatalogSearchRoots()
        )
        return ChatSessionController.promptSkills(
            withNames: ChatSessionController.promptSkillNames(
                of: selectedAgent,
                in: availableSkills
            ),
            in: availableSkills
        )
    }

    /// Points the runner's prompt-skill selection of `sessionID` at the skills
    /// the session runs with (``effectiveAgentSkills(sessionID:selectedAgent:)``).
    /// The turns the session runs begin with it, whichever channel starts them:
    /// the editor's prompts and the turns of the slot's Telegram channel.
    func applySelectedAgentSkills(
        sessionID: String,
        selectedAgent: AgentProfile?
    ) async {
        await sessionRunner.updatePromptSkillSelection(
            effectiveAgentSkills(sessionID: sessionID, selectedAgent: selectedAgent),
            sessionID: sessionID
        )
    }

    /// The prompt skills the turns of `sessionID` run with: the selection its
    /// `/skills` made (``SessionState/skillOverride``), else the ones
    /// `selectedAgent` declares. `session/new` and every prompt resolve them
    /// here, so a `/skills` line is not overwritten by the profile at the next
    /// prompt.
    func effectiveAgentSkills(
        sessionID: String,
        selectedAgent: AgentProfile?
    ) -> [PromptSkill] {
        sessions[sessionID]?.skillOverride
            ?? selectedAgentSkills(for: selectedAgent)
    }

    /// The `/skills` selection a restored session keeps: the skills it was
    /// saved with, when they differ from the ones its agent declares. An empty
    /// selection keeps the agent's, because a saved session written before ACP
    /// recorded the field decodes as empty, so emptiness is no evidence that
    /// the operator deselected everything.
    func restoredSkillOverride(
        savedSkillNames: [String],
        selectedAgent: AgentProfile?
    ) -> [PromptSkill]? {
        guard !savedSkillNames.isEmpty else {
            return nil
        }
        let availableSkills = PromptSkillCatalog.discoverSkills(
            searchRoots: PromptSkillCatalog.appCatalogSearchRoots()
        )
        let savedSkills = ChatSessionController.promptSkills(
            matching: savedSkillNames,
            in: availableSkills
        )
        // A selection of skills that are no longer installed is no selection:
        // the profile's own skills apply.
        guard !savedSkills.isEmpty,
              savedSkills != selectedAgentSkills(for: selectedAgent) else {
            return nil
        }
        return savedSkills
    }

}
