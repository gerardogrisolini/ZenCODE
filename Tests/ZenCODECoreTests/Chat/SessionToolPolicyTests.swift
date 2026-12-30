//
//  SessionToolPolicyTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 29/12/26.
//
//  What the `sessions.*` tools cannot do for the user: give an answer that only
//  the user gives, and send a command that only the user runs.
//

import Foundation
import Testing
@testable import ZenCODERuntime

@Suite
struct SessionToolPolicyTests {
    @Test
    func anAnswerNeverGivesWhatOnlyTheUserDecides() throws {
        let folder = URL(fileURLWithPath: "/tmp", isDirectory: true)
        let consent = AgentToolAuthorizationRequest(
            sessionID: "session",
            toolCallID: "call",
            toolName: "local.exec",
            title: "Run",
            kind: "execute",
            command: "ls",
            workingDirectory: folder.path
        )
        let usersAlone: [ChatPendingRequest.Kind] = [
            .toolConsent(consent),
            .workspaceAccess(ChatWorkspaceAccessRequest(workspaceURL: folder, toolTitles: [])),
            .pickAttachment(startingAt: folder),
            .pickAttachments(startingAt: folder)
        ]
        for kind in usersAlone {
            #expect(kind.isUserOnly)
            let error = #expect(throws: SessionToolError.self) {
                try SessionToolAnswer(to: kind, choices: ["yes"], text: "yes")
            }
            #expect(error?.errorDescription == SessionToolSurface.app.userOnlyText)
        }

        let menu = ChatPendingRequest.Kind.chooseOne(
            title: "Model",
            items: [ChatChoiceItem(id: "a", title: "Alpha"), ChatChoiceItem(id: "b", title: "Beta")],
            selectedID: nil
        )
        #expect(!menu.isUserOnly)
        #expect(try SessionToolAnswer(to: menu, choices: ["Beta"], text: nil).requestAnswer == .choice("b"))
    }

    @Test
    func aPromptCannotRemovePlansOrRunAnotherCommand() throws {
        for prompt in ["Fix the parser.", "/plan approve"] {
            #expect(try SessionToolPrompt.line(for: prompt) == prompt)
        }
        for prompt in ["/plan delete", "/plan clear", "/exit"] {
            #expect(throws: SessionToolError.self) {
                try SessionToolPrompt.line(for: prompt)
            }
        }
        // Only a host that lets a prompt end its session takes `/exit`.
        #expect(try SessionToolPrompt.line(for: "/exit", acceptsExit: true) == "/exit")
        for prompt in ["/exit now", "/plan delete"] {
            #expect(throws: SessionToolError.self) {
                try SessionToolPrompt.line(for: prompt, acceptsExit: true)
            }
        }
    }
}
