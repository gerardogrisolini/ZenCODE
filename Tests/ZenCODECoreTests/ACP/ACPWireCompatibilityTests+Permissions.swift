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
//  fields. The announcement claims no file of the project, though: an
//  irreversible request (`destructive`), which the permission presents as
//  `delete`, is announced as the open `other` kind with no location, because
//  the request names the workspace and not the file a `git.push` never
//  changes.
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

    /// An irreversible request keeps the contract of its permission: the
    /// `kind` it declares (`destructive` → `delete`), its title, and the only
    /// location it can name, the workspace.
    @Test
    func delegatedDestructivePermissionKeepsItsDeclaredKindAndWorkspace() throws {
        let request = Self.delegatedPushRequest()

        let params = JSONValue.acpValue(from: ACPConsentHost.permissionParams(for: request))
        let toolCall = try permissionToolCall(for: request)

        #expect(params.objectValue?["sessionId"] == .string("session"))
        #expect(toolCall["toolCallId"] == .string("acp:tool:agent-1:call_push"))
        #expect(toolCall["title"] == .string("[agent Worker] git.push: Push to remote"))
        #expect(toolCall["kind"] == .string("delete"))
        #expect(toolCall["status"] == .string("pending"))
        #expect(toolCall["locations"] == .array([.object(["path": .string("/tmp/project")])]))
        #expect(toolCall["rawInput"]?.objectValue?["command"] == .string("git push origin main"))
        #expect(toolCall["_meta"] == nil)
    }

    /// A `git.push` removes no file, so the `tool_call` that announces the
    /// delegated call claims none: it is the open `other` kind, which shows the
    /// title, and names no location, while the permission written right after
    /// it keeps declaring `delete` (see the test above).
    @Test
    func delegatedDestructiveToolCallAnnouncementClaimsNoFile() throws {
        let request = Self.delegatedPushRequest()

        let announcement = try #require(
            JSONValue.acpValue(from: ACPConsentHost.delegatedToolCallAnnouncement(for: request)).objectValue
        )
        let toolCall = try permissionToolCall(for: request)

        #expect(announcement["sessionUpdate"] == .string("tool_call"))
        #expect(announcement["name"] == .string("git.push"))
        #expect(announcement["status"] == .string("pending"))
        #expect(announcement["content"] == .array([]))
        #expect(announcement["kind"] == .string("other"))
        #expect(announcement["locations"] == .array([]))
        #expect(announcement["_meta"] == nil)
        // The permission keeps what the announcement no longer claims.
        #expect(toolCall["kind"] == .string("delete"))
        // Everything a client shows about the call is the permission's own.
        for field in ["toolCallId", "title", "rawInput"] {
            #expect(announcement[field] == toolCall[field])
        }
    }

    private static func delegatedPushRequest() -> AgentToolAuthorizationRequest {
        AgentToolAuthorizationRequest(
            sessionID: "child-session",
            toolCallID: "call_push",
            toolName: "git.push",
            title: "Push to remote",
            kind: "destructive",
            command: "git push origin main",
            workingDirectory: "/tmp/project",
            delegatedIdentity: .init(agentID: "agent-1", rootSessionID: "session")
        ).namingDelegatedAgent("Worker")
    }
}
