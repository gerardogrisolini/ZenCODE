//
//  ACPWireCompatibilityTests+Permissions.swift
//  ZenCODE
//
//  Wire compatibility tests of the `toolCall` of `session/request_permission`:
//  standard ACP v1 fields only (`rawInput`, `title`, `kind`, `status`), never
//  `_meta.rawInput`, and a title that names the tool, as the title of every
//  tool call does: the tool and the command of a shell request
//  (`local.exec git diff --check HEAD`), the tool and the readable title of
//  any other (`local.delete: Delete /x`). A delegated agent's request names
//  the agent first in its title (`[agent Worker] local.exec swift build`) and
//  in its content, and its call is announced by a `tool_call` with the same
//  fields.
//

import Foundation
@testable import ZenCODECore
@testable import ZenCODERuntime
import Testing
import ToolCore

extension ACPCompatibilityTests {
    private func permissionToolCall(
        for request: AgentToolAuthorizationRequest
    ) throws -> [String: JSONValue] {
        let params = JSONValue.acpValue(from: ACPConsentHost.permissionParams(for: request))
        return try #require(params.objectValue?["toolCall"]?.objectValue)
    }

    @Test
    func shellPermissionToolCallCarriesStandardRawInputAndTheToolAndCommandTitle() throws {
        let request = AgentToolAuthorizationRequest(
            sessionID: "session",
            toolCallID: "call_exec",
            toolName: "local.exec",
            title: "Run git",
            kind: "execute",
            command: "git diff --check HEAD",
            workingDirectory: "/tmp/project"
        )

        let toolCall = try permissionToolCall(for: request)

        #expect(toolCall["toolCallId"] == .string("call_exec"))
        #expect(toolCall["title"] == .string("local.exec git diff --check HEAD"))
        #expect(toolCall["kind"] == .string("execute"))
        #expect(toolCall["status"] == .string("pending"))
        #expect(toolCall["rawInput"] == .object([
            "command": .string("git diff --check HEAD"),
            "workingDirectory": .string("/tmp/project"),
            "description": .string("Run shell command in /tmp/project"),
        ]))
        #expect(toolCall["locations"] == .array([.object(["path": .string("/tmp/project")])]))
        #expect(toolCall["_meta"] == nil)
    }

    @Test
    func nonShellPermissionToolCallTitlesTheToolBeforeItsReadableTitle() throws {
        let request = AgentToolAuthorizationRequest(
            sessionID: "session",
            toolCallID: "call_delete",
            toolName: "local.delete",
            title: "Delete /tmp/outside/build",
            kind: "destructive",
            command: "delete -r /tmp/outside/build",
            workingDirectory: "/tmp/project"
        )

        let toolCall = try permissionToolCall(for: request)

        #expect(toolCall["title"] == .string("local.delete: Delete /tmp/outside/build"))
        #expect(toolCall["kind"] == .string("delete"))
        #expect(toolCall["status"] == .string("pending"))
        // The request carries the operation the runtime described for
        // consent, not the original tool arguments.
        #expect(toolCall["rawInput"]?.objectValue?["command"] == .string("delete -r /tmp/outside/build"))
        #expect(toolCall["rawInput"]?.objectValue?["workingDirectory"] == .string("/tmp/project"))
        #expect(toolCall["_meta"] == nil)
    }

    @Test
    func delegatedShellPermissionNamesTheAgentInTheTitleAndInTheContent() throws {
        let request = AgentToolAuthorizationRequest(
            sessionID: "child-session",
            toolCallID: "call_exec",
            toolName: "local.exec",
            title: "Run swift",
            kind: "execute",
            command: "swift build",
            workingDirectory: "/tmp/project",
            delegatedIdentity: .init(agentID: "agent-1", rootSessionID: "session")
        ).namingDelegatedAgent("Worker")
        // The terminal and Telegram keep the title that names the agent.
        #expect(request.title == "[agent Worker] Run swift")
        #expect(request.delegatedAgentName == "Worker")

        let params = JSONValue.acpValue(from: ACPConsentHost.permissionParams(for: request))
        let toolCall = try permissionToolCall(for: request)

        #expect(params.objectValue?["sessionId"] == .string("session"))
        #expect(toolCall["title"] == .string("[agent Worker] local.exec swift build"))
        #expect(toolCall["toolCallId"] == .string("acp:tool:agent-1:call_exec"))
        #expect(toolCall["rawInput"]?.objectValue?["command"] == .string("swift build"))
        #expect(toolCall["_meta"] == nil)
        let text = toolCall["content"]?.arrayValue?.first?.objectValue?["content"]?.objectValue?["text"]
        #expect(text == .string("Requested by Worker\n\nDirectory:\n/tmp/project\n\nCommand:\nswift build"))
    }

    @Test
    func delegatedNonShellPermissionNamesTheAgentBeforeTheToolInItsTitle() throws {
        let request = AgentToolAuthorizationRequest(
            sessionID: "child-session",
            toolCallID: "call_delete",
            toolName: "local.delete",
            title: "Delete /tmp/outside/build",
            kind: "destructive",
            command: "delete -r /tmp/outside/build",
            workingDirectory: "/tmp/project",
            delegatedIdentity: .init(agentID: "agent-1", rootSessionID: "session")
        ).namingDelegatedAgent("Worker")

        let toolCall = try permissionToolCall(for: request)

        // The agent comes once: the runner's own `[agent Worker]` prefix of the
        // request's title is not repeated.
        #expect(toolCall["title"] == .string("[agent Worker] local.delete: Delete /tmp/outside/build"))
        let text = toolCall["content"]?.arrayValue?.first?.objectValue?["content"]?.objectValue?["text"]?.acpStringValue
        #expect(text?.hasPrefix("Requested by Worker\n\n") == true)
    }

    /// A delegated request the runner did not name falls back to the agent's
    /// id, in its title and in its content.
    @Test
    func delegatedPermissionWithoutANameNamesTheAgentByItsID() throws {
        let request = AgentToolAuthorizationRequest(
            sessionID: "child-session",
            toolCallID: "call_delete",
            toolName: "local.delete",
            title: "Delete /tmp/x",
            kind: "destructive",
            command: "delete /tmp/x",
            workingDirectory: "/tmp/project",
            delegatedIdentity: .init(agentID: "agent-1", rootSessionID: "session")
        )

        let toolCall = try permissionToolCall(for: request)

        #expect(toolCall["title"] == .string("[agent agent-1] local.delete: Delete /tmp/x"))
        let text = toolCall["content"]?.arrayValue?.first?.objectValue?["content"]?.objectValue?["text"]?.acpStringValue
        #expect(text?.hasPrefix("Requested by agent-1\n\n") == true)
    }

    /// A title that already starts with the name of the tool does not repeat
    /// it, and a request without a tool name is titled as it always was.
    @Test
    func permissionTitleDoesNotRepeatTheToolNameItAlreadyStartsWith() throws {
        let namedByItself = AgentToolAuthorizationRequest(
            sessionID: "session", toolCallID: "call_delete", toolName: "local.delete",
            title: "local.delete /tmp/x", kind: "destructive", command: "delete /tmp/x",
            workingDirectory: "/tmp/project"
        )
        let shellStartingWithTheTool = AgentToolAuthorizationRequest(
            sessionID: "session", toolCallID: "call_git", toolName: "git",
            title: "Run git", kind: "execute", command: "git push origin main",
            workingDirectory: "/tmp/project"
        )
        let withoutToolName = AgentToolAuthorizationRequest(
            sessionID: "session", toolCallID: "call_unnamed", toolName: "  ",
            title: "Delete /tmp/x", kind: "destructive", command: "delete /tmp/x",
            workingDirectory: "/tmp/project"
        )

        #expect(try permissionToolCall(for: namedByItself)["title"] == .string("local.delete /tmp/x"))
        #expect(try permissionToolCall(for: shellStartingWithTheTool)["title"] == .string("git push origin main"))
        #expect(try permissionToolCall(for: withoutToolName)["title"] == .string("Delete /tmp/x"))
    }

    /// The delegated agent's name comes first, before a title that already
    /// starts with the tool's name too.
    @Test
    func delegatedPermissionTitleNamesTheAgentOnceBeforeATitleThatStartsWithTheTool() throws {
        let request = AgentToolAuthorizationRequest(
            sessionID: "child-session", toolCallID: "call_delete", toolName: "local.delete",
            title: "local.delete /tmp/x", kind: "destructive", command: "delete /tmp/x",
            workingDirectory: "/tmp/project",
            delegatedIdentity: .init(agentID: "agent-1", rootSessionID: "session")
        ).namingDelegatedAgent("Worker")

        #expect(try permissionToolCall(for: request)["title"] == .string("[agent Worker] local.delete /tmp/x"))
    }

    /// The `tool_call` that announces a delegated call before its permission:
    /// the permission's id, title, kind, locations and `rawInput`, the tool's
    /// `name`, `pending`, and no content, with no `_meta`.
    @Test
    func delegatedToolCallAnnouncementMatchesItsPermission() throws {
        let request = AgentToolAuthorizationRequest(
            sessionID: "child-session",
            toolCallID: "call_exec",
            toolName: "local.exec",
            title: "Run swift",
            kind: "execute",
            command: "swift build",
            workingDirectory: "/tmp/project",
            delegatedIdentity: .init(agentID: "agent-1", rootSessionID: "session")
        ).namingDelegatedAgent("Worker")

        let announcement = try #require(
            JSONValue.acpValue(from: ACPConsentHost.delegatedToolCallAnnouncement(for: request)).objectValue
        )
        let toolCall = try permissionToolCall(for: request)

        #expect(announcement["sessionUpdate"] == .string("tool_call"))
        #expect(announcement["name"] == .string("local.exec"))
        #expect(announcement["status"] == .string("pending"))
        #expect(announcement["content"] == .array([]))
        #expect(announcement["_meta"] == nil)
        for field in ["toolCallId", "title", "kind", "locations", "rawInput"] {
            #expect(announcement[field] == toolCall[field])
        }
    }

    @Test
    func titleWithoutDelegatedAgentKeepsATitleTheRunnerDidNotName() {
        let plain = AgentToolAuthorizationRequest(
            sessionID: "session", toolCallID: "call", toolName: "local.exec",
            title: "[agent Worker] Run swift", kind: "execute", command: "swift build",
            workingDirectory: "/tmp"
        )
        #expect(plain.titleWithoutDelegatedAgent == "[agent Worker] Run swift")
        let named = plain.withTitle("Run swift").namingDelegatedAgent("Worker")
        #expect(named.titleWithoutDelegatedAgent == "Run swift")
        // Retitling keeps the name: only the title changes.
        #expect(named.withTitle("Run swift").delegatedAgentName == "Worker")
    }
}
