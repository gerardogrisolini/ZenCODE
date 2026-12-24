//
//  ACPWireCompatibilityTests+Permissions.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  Wire compatibility tests of the `toolCall` of `session/request_permission`.
//  It is a `ToolCallUpdate` the client merges into the call it already shows,
//  so the permission never changes the description of a call the client knows:
//  then it carries the id and the consent text alone (`toolCallId`, `status`,
//  `content`). A call the client does not know is described by the request
//  itself: the id, a readable title, the workspace as its location, `rawInput`,
//  and the consent text. Neither form carries a `kind` (the call keeps the one
//  it was announced with) nor `_meta`, and the text of the consent names the
//  delegated agent that asks, when one does.
//
//  The title of the self-describing form names the tool, as the title of every
//  tool call does: the tool and the command of a shell request
//  (`local.exec git diff --check HEAD`), the tool and the readable title of
//  any other (`local.delete: Delete /x`). Its `rawInput.description` says a
//  shell command runs (`Run shell command in /tmp/project`) or repeats the
//  request's own readable title (`Push to remote in /tmp/project`). A delegated
//  agent's request names the agent first in its title
//  (`[agent Worker] local.exec swift build`) and in its content.
//
//  A delegated call the client does not know is announced by a `tool_call`
//  with the same fields and the open `other` kind, and then its permission is
//  the known form (the client knows it now). The announcement claims no file of
//  the project: an irreversible request (`destructive`) is announced with no
//  location either, because the request names the workspace and not the file a
//  `sample.push` never changes.
//

import Foundation
@testable import ZenCODECore
@testable import ZenCODERuntime
import Testing
import ToolCore

extension ACPCompatibilityTests {
    private func permissionToolCall(
        for request: AgentToolAuthorizationRequest,
        clientKnowsCall: Bool
    ) throws -> [String: JSONValue] {
        let params = JSONValue.acpValue(from: ACPConsentHost.permissionParams(
            for: request,
            clientKnowsCall: clientKnowsCall
        ))
        return try #require(params.objectValue?["toolCall"]?.objectValue)
    }

    /// A shell request of the session's own agent (`local.exec`).
    private static func shellRequest() -> AgentToolAuthorizationRequest {
        AgentToolAuthorizationRequest(
            sessionID: "session",
            toolCallID: "call_exec",
            toolName: "local.exec",
            title: "Run git",
            kind: "execute",
            command: "git diff --check HEAD",
            workingDirectory: "/tmp/project"
        )
    }

    /// A shell request of the delegated agent `Worker`.
    private static func delegatedShellRequest() -> AgentToolAuthorizationRequest {
        AgentToolAuthorizationRequest(
            sessionID: "child-session",
            toolCallID: "call_exec",
            toolName: "local.exec",
            title: "Run swift",
            kind: "execute",
            command: "swift build",
            workingDirectory: "/tmp/project",
            delegatedIdentity: .init(agentID: "agent-1", rootSessionID: "session")
        ).namingDelegatedAgent("Worker")
    }

    private static func delegatedPushRequest() -> AgentToolAuthorizationRequest {
        AgentToolAuthorizationRequest(
            sessionID: "child-session",
            toolCallID: "call_push",
            toolName: "sample.push",
            title: "Push to remote",
            kind: "destructive",
            command: "push origin main",
            workingDirectory: "/tmp/project",
            delegatedIdentity: .init(agentID: "agent-1", rootSessionID: "session")
        ).namingDelegatedAgent("Worker")
    }

    /// A call the client already shows is not described again: the permission
    /// carries its id, the status the client shows while it waits, and the text
    /// of the consent, and nothing that would overwrite the row.
    @Test
    func knownToolCallPermissionCarriesTheConsentAlone() throws {
        let request = Self.shellRequest()

        let params = JSONValue.acpValue(from: ACPConsentHost.permissionParams(
            for: request,
            clientKnowsCall: true
        ))
        let toolCall = try permissionToolCall(for: request, clientKnowsCall: true)

        #expect(params.objectValue?["sessionId"] == .string("session"))
        #expect(Set(toolCall.keys) == ["toolCallId", "status", "content"])
        #expect(toolCall["toolCallId"] == .string("call_exec"))
        #expect(toolCall["status"] == .string("pending"))
        // The row keeps its title, its locations, and its `rawInput`: the
        // completion never repeats them, so a value written here would stay.
        #expect(toolCall["title"] == nil)
        #expect(toolCall["locations"] == nil)
        #expect(toolCall["rawInput"] == nil)
        #expect(toolCall["kind"] == nil)
        #expect(toolCall["_meta"] == nil)
        let text = toolCall["content"]?.arrayValue?.first?.objectValue?["content"]?.objectValue?["text"]
        #expect(text == .string("Directory:\n/tmp/project\n\nCommand:\ngit diff --check HEAD"))
    }

    @Test
    func shellPermissionToolCallCarriesStandardRawInputAndTheToolAndCommandTitle() throws {
        let request = Self.shellRequest()

        let toolCall = try permissionToolCall(for: request, clientKnowsCall: false)

        #expect(Set(toolCall.keys) == ["toolCallId", "title", "status", "locations", "rawInput", "content"])
        #expect(toolCall["toolCallId"] == .string("call_exec"))
        #expect(toolCall["title"] == .string("local.exec git diff --check HEAD"))
        // No `kind`: the call was announced with one already, and this is a
        // `ToolCallUpdate` the client merges into it.
        #expect(toolCall["kind"] == nil)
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
        let request = Self.delegatedShellRequest()
        // The terminal and Telegram keep the title that names the agent.
        #expect(request.title == "[agent Worker] Run swift")
        #expect(request.delegatedAgentName == "Worker")

        let params = JSONValue.acpValue(from: ACPConsentHost.permissionParams(
            for: request,
            clientKnowsCall: false
        ))
        let toolCall = try permissionToolCall(for: request, clientKnowsCall: false)

        #expect(params.objectValue?["sessionId"] == .string("session"))
        #expect(toolCall["title"] == .string("[agent Worker] local.exec swift build"))
        #expect(toolCall["toolCallId"] == .string("acp:tool:agent-1:call_exec"))
        #expect(toolCall["rawInput"]?.objectValue?["command"] == .string("swift build"))
        #expect(toolCall["rawInput"]?.objectValue?["description"] == .string("Run shell command in /tmp/project"))
        #expect(toolCall["_meta"] == nil)
        let text = toolCall["content"]?.arrayValue?.first?.objectValue?["content"]?.objectValue?["text"]
        #expect(text == .string("Requested by Worker\n\nDirectory:\n/tmp/project\n\nCommand:\nswift build"))
    }

    /// The `tool_call` that announces a delegated call before its permission:
    /// the fields of the permission of a call the client does not know (id,
    /// title, locations, `rawInput`), the tool's `name`, the open `other` kind,
    /// `pending`, and no content, with no `_meta`.
    @Test
    func delegatedToolCallAnnouncementMatchesItsPermission() throws {
        let request = Self.delegatedShellRequest()

        let announcement = try #require(
            JSONValue.acpValue(from: ACPConsentHost.delegatedToolCallAnnouncement(for: request)).objectValue
        )
        let toolCall = try permissionToolCall(for: request, clientKnowsCall: false)

        #expect(announcement["sessionUpdate"] == .string("tool_call"))
        #expect(announcement["name"] == .string("local.exec"))
        #expect(announcement["kind"] == .string("other"))
        #expect(announcement["status"] == .string("pending"))
        #expect(announcement["content"] == .array([]))
        #expect(announcement["_meta"] == nil)
        for field in ["toolCallId", "title", "locations", "rawInput"] {
            #expect(announcement[field] == toolCall[field])
        }
    }

    /// After the announcement the client knows the call, so the permission that
    /// follows is the known form: the same id and the consent alone.
    @Test
    func announcedDelegatedPermissionDescribesTheCallOnlyOnce() throws {
        let request = Self.delegatedShellRequest()

        let announcement = try #require(
            JSONValue.acpValue(from: ACPConsentHost.delegatedToolCallAnnouncement(for: request)).objectValue
        )
        let toolCall = try permissionToolCall(for: request, clientKnowsCall: true)

        #expect(Set(toolCall.keys) == ["toolCallId", "status", "content"])
        #expect(toolCall["toolCallId"] == announcement["toolCallId"])
        #expect(toolCall["title"] == nil)
        #expect(toolCall["locations"] == nil)
        #expect(toolCall["rawInput"] == nil)
        #expect(toolCall["kind"] == nil)
    }

    /// An irreversible request keeps the contract of its permission: its
    /// title, and the only location it can name, the workspace. It declares no
    /// `kind`, so it never changes the one the call was announced with.
    @Test
    func delegatedDestructivePermissionKeepsItsTitleAndWorkspace() throws {
        let request = Self.delegatedPushRequest()

        let params = JSONValue.acpValue(from: ACPConsentHost.permissionParams(
            for: request,
            clientKnowsCall: false
        ))
        let toolCall = try permissionToolCall(for: request, clientKnowsCall: false)

        #expect(params.objectValue?["sessionId"] == .string("session"))
        #expect(toolCall["toolCallId"] == .string("acp:tool:agent-1:call_push"))
        #expect(toolCall["title"] == .string("[agent Worker] sample.push: Push to remote"))
        #expect(toolCall["kind"] == nil)
        #expect(toolCall["status"] == .string("pending"))
        #expect(toolCall["locations"] == .array([.object(["path": .string("/tmp/project")])]))
        #expect(toolCall["rawInput"]?.objectValue?["command"] == .string("push origin main"))
        // A request that runs no shell command says what it does: the title of
        // the operation, not `Run shell command`.
        #expect(toolCall["rawInput"]?.objectValue?["description"] == .string("Push to remote in /tmp/project"))
        #expect(toolCall["rawInput"]?.objectValue?["workingDirectory"] == .string("/tmp/project"))
        #expect(toolCall["_meta"] == nil)
    }

    /// A `sample.push` removes no file, so the `tool_call` that announces the
    /// delegated call claims none: it is the open `other` kind, which shows the
    /// title, and names no location.
    @Test
    func delegatedDestructiveToolCallAnnouncementClaimsNoFile() throws {
        let request = Self.delegatedPushRequest()

        let announcement = try #require(
            JSONValue.acpValue(from: ACPConsentHost.delegatedToolCallAnnouncement(for: request)).objectValue
        )
        let toolCall = try permissionToolCall(for: request, clientKnowsCall: false)

        #expect(announcement["sessionUpdate"] == .string("tool_call"))
        #expect(announcement["name"] == .string("sample.push"))
        #expect(announcement["status"] == .string("pending"))
        #expect(announcement["content"] == .array([]))
        #expect(announcement["kind"] == .string("other"))
        #expect(announcement["locations"] == .array([]))
        #expect(announcement["_meta"] == nil)
        // The permission describes the same call, and claims no kind of its own.
        #expect(toolCall["kind"] == nil)
        // Everything a client shows about the call is the permission's own.
        for field in ["toolCallId", "title", "rawInput"] {
            #expect(announcement[field] == toolCall[field])
        }
    }
}
