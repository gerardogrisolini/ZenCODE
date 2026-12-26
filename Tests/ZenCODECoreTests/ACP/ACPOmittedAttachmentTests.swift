//
//  ACPOmittedAttachmentTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/12/26.
//
//  What a prompt carries and the model does not receive: the client is told, with
//  a notice when it reads them, and the turn goes on.
//

import Foundation
import Testing
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite(.timeLimit(.minutes(1)))
struct ACPOmittedAttachmentTests {
    private static var text: [String: Any] { ["type": "text", "text": "Look"] }
    private static var document: [String: Any] {
        [
            "type": "resource",
            "resource": ["uri": "file:///work/a.pdf", "mimeType": "application/pdf", "blob": "AQID"],
        ]
    }
    private static var audio: [String: Any] { ["type": "audio", "mimeType": "audio/wav", "data": "AQID"] }

    private static func plan(_ blocks: [[String: Any]]) -> ACPPromptAttachmentPlan {
        ZenCODEACPBridge.attachmentPlan(from: blocks, renderedPromptText: "", cwd: "/work")
    }

    @Test
    func thePlanSaysWhatItLeavesOutAndWhy() {
        let limit = ZenCODEACPBridge.maximumAttachmentBytes
        func image(_ name: String, bytes: Int) -> [String: Any] {
            ["type": "image", "mimeType": "image/png", "name": name, "data": Data(count: bytes).base64EncodedString()]
        }
        let plan = Self.plan([
            Self.text, image("big.png", bytes: limit + 1), image("fits.png", bytes: limit), Self.document, Self.audio,
        ])
        #expect(plan.attachments.map(\.originalFilename) == ["fits.png"])
        #expect(plan.omissions == [
            "big.png (larger than 20 MB)",
            "application/pdf (not an image or a video)",
            "audio/wav (not an image or a video)",
        ])
    }

    /// The text of a resource is in the prompt, and a link is only named there:
    /// neither is an attachment.
    @Test
    func contextIsNoAttachment() {
        let plan = Self.plan([
            ["type": "resource", "resource": ["uri": "file:///work/a.md", "mimeType": "text/markdown", "text": "# A"]],
            ["type": "resource_link", "uri": "file:///work/a.pdf", "name": "a.pdf", "mimeType": "application/pdf"],
        ])
        #expect(plan.attachments.isEmpty)
        #expect(plan.omissions.isEmpty)
    }

    @Test
    func aV1ClientReadsAMessageOfItsOwnBeforeTheAnswer() async throws {
        try await ACPV2SetupConnection.withWorkspace { workspace in
            let client = try await ACPV2SetupConnection(workspace: workspace, version: .v1)
            let sessionID = try await client.newSession()
            let prompt = client.start("session/prompt", [
                "sessionId": sessionID, "prompt": [Self.text, Self.audio],
            ])
            let turn = try await client.backend.nextTurn()
            await turn.emit(.content("Hi"))
            turn.finish("Hi")
            await prompt.handler.value

            #expect(try client.result(prompt.id)["stopReason"] as? String == "end_turn")
            let messages = client.updates("agent_message_chunk")
            #expect(messages.map { ($0["content"] as? [String: Any])?["text"] as? String } == [
                "ZenCODE: The model does not receive audio/wav (not an image or a video).\n\n", "Hi",
            ])
            #expect(Set(messages.map { $0["messageId"] as? String }).count == 2)
            await client.bridge.shutdown()
        }
    }

    @Test
    func aV1ClientThatReadsNoticesGetsOneInstead() async throws {
        try await ACPV2SetupConnection.withWorkspace { workspace in
            let client = try await ACPV2SetupConnection(
                workspace: workspace, version: .v1, capabilities: ["session": ["notices": [:]]]
            )
            let sessionID = try await client.newSession()
            let prompt = client.start("session/prompt", [
                "sessionId": sessionID, "prompt": [Self.text, Self.audio],
            ])
            try await client.backend.nextTurn().finish("Hi")
            await prompt.handler.value
            #expect(client.updates("notice").map { $0["title"] as? String } == ["Attachment not sent"])
            #expect(client.updates("agent_message_chunk").isEmpty)
            await client.bridge.shutdown()
        }
    }

    @Test
    func aV2ClientReadsANoticeOnceItsPromptIsInserted() async throws {
        try await ACPV2SetupConnection.run { client in
            let sessionID = try await client.newSession()
            let index = client.transport.messageCount
            let prompt = client.start("session/prompt", [
                "sessionId": sessionID, "prompt": [Self.text, Self.document],
            ])
            try await client.backend.nextTurn().finish("Hi")
            await prompt.handler.value

            let kinds = client.trace(from: index).filter { $0.hasPrefix("state") || $0 == "notice" }
            #expect(kinds == ["state running", "notice", "state idle"])
            let notice = try #require(client.updates("notice", from: index).first)
            #expect(notice["severity"] as? String == "warning")
            #expect(notice["description"] as? String
                == "The model does not receive application/pdf (not an image or a video).")
        }
    }
}
