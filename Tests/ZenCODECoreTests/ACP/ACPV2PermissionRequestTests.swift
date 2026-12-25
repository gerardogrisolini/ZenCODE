//
//  ACPV2PermissionRequestTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//
//  The `session/request_permission` of an ACP v2 connection: its title,
//  description and subject, the names of its options, and which answers
//  decide.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
import ZenCODERuntime

private func shellRequest(
    _ command: String = "git push",
    title: String = "Run git",
    workingDirectory: String = "/work/project",
    toolCallID: String = "call_1"
) -> AgentToolAuthorizationRequest {
    AgentToolAuthorizationRequest(
        sessionID: "session",
        toolCallID: toolCallID,
        toolName: "local.exec",
        title: title,
        kind: "execute",
        command: command,
        workingDirectory: workingDirectory
    )
}

private func deleteRequest() -> AgentToolAuthorizationRequest {
    AgentToolAuthorizationRequest(
        sessionID: "session",
        toolCallID: "call_2",
        toolName: "local.delete",
        title: "Delete /tmp/x",
        kind: "destructive",
        command: "delete -r /tmp/x",
        workingDirectory: "/work/project"
    )
}

private func delegated(_ request: AgentToolAuthorizationRequest) -> AgentToolAuthorizationRequest {
    AgentToolAuthorizationRequest(
        sessionID: "child",
        toolCallID: request.toolCallID,
        toolName: request.toolName,
        title: request.title,
        kind: request.kind,
        command: request.command,
        workingDirectory: request.workingDirectory,
        delegatedIdentity: .init(agentID: "agent-1", rootSessionID: "session")
    ).namingDelegatedAgent("Worker")
}

private func params(
    _ request: AgentToolAuthorizationRequest,
    clientKnowsCall: Bool = true,
    target: ACPPermissionTarget? = nil
) -> [String: JSONValue] {
    JSONValue.acpValue(from: ACPConsentHost.permissionParamsV2(
        for: request,
        clientKnowsCall: clientKnowsCall,
        target: target
    )).objectValue ?? [:]
}

private func text(_ value: String) -> JSONValue {
    .string(value)
}

@Suite
struct ACPV2PermissionRequestTests {
    // MARK: - Shape

    @Test
    func aShellCommandIsTheCommandSubject() {
        let params = params(shellRequest())

        #expect(Set(params.keys) == ["sessionId", "title", "description", "subject", "options"])
        #expect(params["sessionId"] == text("session"))
        #expect(params["title"] == text("Run git"))
        #expect(params["description"] == text("""
        ```text
        Directory:
        /work/project

        Command:
        git push
        ```
        """))
        #expect(params["subject"] == .object([
            "type": text("command"),
            "command": text("git push"),
            "cwd": text("/work/project"),
            "toolCallId": text("call_1")
        ]))
    }

    /// The command of a feature's tool is asked as a shell command too, and a
    /// call without an id names none.
    @Test
    func theCommandIsGivenWholeAndAnUnknownCallIsNotNamed() {
        let command = "echo one &&\nrm -rf build"
        let params = params(shellRequest(command, toolCallID: ""), clientKnowsCall: false)

        #expect(params["subject"] == .object([
            "type": text("command"),
            "command": text(command),
            "cwd": text("/work/project")
        ]))
    }

    @Test
    func aKnownCallCarriesItsStateAlone() {
        let params = params(deleteRequest())

        #expect(params["title"] == text("Delete /tmp/x"))
        #expect(params["subject"] == .object([
            "type": text("tool_call"),
            "toolCall": .object(["toolCallId": text("call_2"), "status": text("pending")])
        ]))
    }

    @Test
    func anUnknownCallIsDescribedWithoutContentOrKind() throws {
        let params = params(deleteRequest(), clientKnowsCall: false)
        let toolCall = try #require(params["subject"]?.objectValue?["toolCall"]?.objectValue)

        #expect(Set(toolCall.keys) == ["toolCallId", "status", "title", "locations", "rawInput"])
        #expect(toolCall["title"] == text("local.delete: Delete /tmp/x"))
        #expect(toolCall["locations"] == .array([.object(["path": text("/work/project")])]))
    }

    /// The `cwd` of a command subject must be absolute.
    @Test
    func aCommandWithoutAnAbsoluteDirectoryIsItsToolCall() throws {
        let params = params(shellRequest(workingDirectory: "project"))

        #expect(params["subject"]?.objectValue?["type"] == text("tool_call"))
        #expect(try #require(params["description"]?.acpStringValue).contains("git push"))
    }

    @Test
    func aDelegatedRequestNamesItsAgentAndItsRootSession() {
        let params = params(delegated(shellRequest()))

        #expect(params["sessionId"] == text("session"))
        #expect(params["title"] == text("[agent Worker] Run git"))
        #expect(params["description"]?.acpStringValue?.hasPrefix("```text\nRequested by Worker\n\n") == true)
        #expect(params["subject"]?.objectValue?["toolCallId"] == text("acp:tool:agent-1:call_1"))
    }

    /// In the child session of the agent the request names no agent: the session
    /// does. The scope of a remembered refusal is still the agent.
    @Test
    func aDelegatedRequestOfAChildSessionIsItsOwn() throws {
        let target = ACPPermissionTarget(sessionID: "child", toolCallID: "call_1#2", namesAgent: false)
        let command = params(delegated(shellRequest()), target: target)
        #expect(command["sessionId"] == text("child"))
        #expect(command["title"] == text("Run git"))
        #expect(command["description"]?.acpStringValue?.hasPrefix("```text\nDirectory:\n") == true)
        #expect(command["subject"]?.objectValue?["toolCallId"] == text("call_1#2"))
        let names = (command["options"]?.arrayValue ?? []).compactMap { $0.objectValue?["name"]?.stringValue }
        #expect(names.last == "Reject the same program for this agent, folder and session")

        let unknown = params(delegated(deleteRequest()), clientKnowsCall: false, target: target)
        let toolCall = try #require(unknown["subject"]?.objectValue?["toolCall"]?.objectValue)
        #expect(toolCall["toolCallId"] == text("call_1#2"))
        #expect(toolCall["title"]?.stringValue?.contains("Worker") == false)
    }

    @Test
    func theTitleIsOneLine() {
        #expect(params(shellRequest(title: "Run\ngit"))["title"] == text("Run git"))
        #expect(params(shellRequest(title: "  "))["title"] == text("local.exec"))
    }

    /// No run of backticks of the command closes the code block it is in.
    @Test
    func theFenceOfTheDescriptionOutlastsTheBackticksOfTheCommand() throws {
        let description = try #require(params(shellRequest("echo ```` x"))["description"]?.acpStringValue)

        #expect(description.hasPrefix("`````text\n"))
        #expect(description.hasSuffix("echo ```` x\n`````"))
    }

    // MARK: - Option names

    static let alwaysNames: [(AgentToolAuthorizationRequest, String, String)] = [
        (
            shellRequest("git push"),
            "Always allow this program, any arguments, any folder, for this session",
            "Reject the same program for this folder and session"
        ),
        (
            shellRequest("git push && rm -rf build"),
            "Always allow these programs, any arguments, any folder, for this session",
            "Reject the same programs for this folder and session"
        ),
        (
            // Its program cannot be told: the whole command is remembered.
            shellRequest("\"$TOOL\" --version"),
            "Always allow this exact operation in any folder, for this session",
            "Reject this exact operation for this folder and session"
        ),
        (
            deleteRequest(),
            "Always allow this exact operation in any folder, for this session",
            "Reject this exact operation for this folder and session"
        ),
        (
            delegated(shellRequest("git push")),
            "Always allow this program, any arguments, any folder, for this session",
            "Reject the same program for this agent, folder and session"
        )
    ]

    @Test(arguments: alwaysNames)
    func theNameOfAnAlwaysSaysWhatIsRemembered(
        request: AgentToolAuthorizationRequest,
        allowed: String,
        rejected: String
    ) {
        let options = ACPConsentHost.permissionOptionsV2(for: request)

        #expect(options.map(\.id) == ["allow_once", "allow_always", "reject_once", "reject_always"])
        #expect(options.map(\.name) == ["Allow Once", allowed, "Reject", rejected])
        #expect(params(request)["options"] == .array(options.map { option in
            .object(["optionId": text(option.id), "name": text(option.name), "kind": text(option.id)])
        }))
    }

    // MARK: - Answers

    private static func decision(_ json: String) throws -> ChatConsentDecision? {
        ACPConsentHost.permissionDecisionV2(
            from: try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8)),
            offered: ACPConsentHost.permissionOptionsV2(for: shellRequest())
        )
    }

    @Test(arguments: [
        ("allow_once", ChatConsentDecision.allowOnce),
        ("allow_always", .allowAlways),
        ("reject_once", .denyOnce),
        ("reject_always", .denyAlways)
    ])
    func anOfferedOptionDecides(optionID: String, expected: ChatConsentDecision) throws {
        let answer = #"{"outcome":{"outcome":"selected","optionId":"\#(optionID)"}}"#

        #expect(try Self.decision(answer) == expected)
    }

    @Test(arguments: [
        #"{"outcome":{"outcome":"cancelled"}}"#,
        #"{"outcome":{"outcome":"cancelled","optionId":"allow_always"}}"#
    ])
    func aCancelledOutcomeIsNoDecision(answer: String) throws {
        #expect(try Self.decision(answer) == nil)
    }

    /// Options the request did not offer, unknown outcomes, and every shape
    /// that is not the one of the schema, the ones v1 tolerates included.
    @Test(arguments: [
        #"{"outcome":{"outcome":"selected","optionId":"allow"}}"#,
        #"{"outcome":{"outcome":"selected","optionId":"ALLOW_ONCE"}}"#,
        #"{"outcome":{"outcome":"selected"}}"#,
        #"{"outcome":{"outcome":"selected","optionID":"allow_once"}}"#,
        #"{"outcome":{"outcome":"selected","confirmKey":"allow_once"}}"#,
        #"{"outcome":{"outcome":"_approved","optionId":"allow_once"}}"#,
        #"{"outcome":{"optionId":"allow_once"}}"#,
        #"{"outcome":"selected","optionId":"allow_once"}"#,
        #"{"selected":{"optionId":"allow_once"}}"#,
        #"{"optionId":"allow_once"}"#,
        #""allow_once""#,
        "{}",
        "null"
    ])
    func anyOtherAnswerNeverApproves(answer: String) throws {
        #expect(try Self.decision(answer) == .denyOnce)
    }
}
