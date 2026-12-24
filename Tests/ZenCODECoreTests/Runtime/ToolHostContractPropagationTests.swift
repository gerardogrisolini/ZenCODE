//
//  ToolHostContractPropagationTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//
//  Every copy of a descriptor or a call keeps the host contract, and neither
//  the contract nor the verification evidence outlives the runtime objects.
//

import FeatureKit
import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

@Suite
struct ToolHostContractPropagationTests {
    private static let contract = ToolHostContract(requiresPreflight: true, effect: .verification)
    private static let evidence = FeatureInvocationVerification(invocation: "check", succeeded: true, summary: "passed")

    private static let descriptor = DirectToolDescriptor(
        name: "sample.run",
        description: "D",
        inputSchema: #"{"type":"object"}"#,
        title: "Run",
        presentation: ToolPresentationDefinition(title: "Run", action: "Run", kind: .read),
        hostContract: contract
    )

    private static let bareCall = DirectAgentToolCall(
        id: "1", name: "sample.run", argumentsObject: ["a": 1], argumentsJSON: "{}"
    )

    @Test
    func theManifestDeclaresTheContractAndIsUnchangedWithoutIt() throws {
        let legacy = #"{"description":"D","inputSchema":"{}","name":"sample.run"}"#
        let declared = #"{"description":"D","hostContract":{"requiresPreflight":true},"inputSchema":"{}","name":"sample.run"}"#
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        for (json, contract) in [(legacy, nil), (declared, ToolHostContract(requiresPreflight: true))] {
            let manifest = try JSONDecoder().decode(SwiftFeatureToolManifest.self, from: Data(json.utf8))
            #expect(manifest.hostContract == contract)
            #expect(manifest.toolDescriptor.hostContract == contract)
            #expect(String(decoding: try encoder.encode(manifest), as: UTF8.self) == json)
        }
        let unreadable = Data(#"{"name":"n","description":"D","inputSchema":"{}","hostContract":1}"#.utf8)
        #expect(
            try JSONDecoder().decode(SwiftFeatureToolManifest.self, from: unreadable).hostContract
                == ToolHostContract(requiresPreflight: true)
        )
    }

    @Test
    func descriptorsAndCallsKeepTheContract() {
        #expect(DirectToolDescriptor(toolDescriptor: Self.descriptor.toolDescriptor) == Self.descriptor)

        let received = RemoteToolWireCatalog(descriptors: [Self.descriptor]).localToolCall(from: Self.bareCall)
        #expect(received.hostContract == Self.contract)
        let replayed = Self.bareCall.presented(withKnown: [Self.descriptor.name: Self.descriptor])
        #expect(replayed == received)
        #expect(Self.bareCall.hostContract == nil)

        let saved = AgentRuntimeToolCall(id: "1", name: "sample.run", argumentsJSON: "{}")
        #expect(TerminalChat.directToolCall(from: saved, descriptor: Self.descriptor).hostContract == Self.contract)
    }

    /// The payloads a provider receives and the history a session saves have no
    /// trace of the contract.
    @Test
    func theContractStaysOutOfProvidersAndHistory() throws {
        let plain = DirectToolDescriptor(
            name: Self.descriptor.name, description: Self.descriptor.description,
            inputSchema: Self.descriptor.inputSchema, title: Self.descriptor.title,
            presentation: Self.descriptor.presentation
        )
        func payloads(_ descriptor: DirectToolDescriptor) throws -> Data {
            let catalog = RemoteToolWireCatalog(descriptors: [descriptor])
            return try JSONSerialization.data(
                withJSONObject: [catalog.chatCompletionToolPayloads, catalog.responsesToolPayloads], options: .sortedKeys
            )
        }
        #expect(try payloads(Self.descriptor) == payloads(plain))

        let call = RemoteToolWireCatalog(descriptors: [Self.descriptor]).localToolCall(from: Self.bareCall)
        let messages = ChatTurnEntry.transcriptMessages(from: [
            ChatTurnEntry(sequence: 1, turnID: 1, kind: .toolCallStarted(call)),
            ChatTurnEntry(sequence: 2, turnID: 1, kind: .toolCallCompleted(call, result: Self.verifiedResult))
        ])
        let history = String(decoding: try JSONEncoder().encode(messages), as: UTF8.self)
        #expect(!history.contains("hostContract"))
        #expect(!history.contains("verification"))
    }

    private static let verifiedResult = DirectAgentToolResult(
        output: "done", summary: "done", elapsed: .seconds(1), verification: evidence
    )

    @Test
    func theEvidenceFollowsTheResultButNotItsProjections() throws {
        let result = Self.verifiedResult
        #expect(result.replacing(modelOutput: "m", fileChanges: []).verification == Self.evidence)
        #expect(result.withElapsed(nil).verification == Self.evidence)
        #expect(result.metadataOnly(for: Self.bareCall).verification == nil)
        #expect(result.withoutVerification() == DirectAgentToolResult(output: "done", summary: "done", elapsed: .seconds(1)))

        let record = try #require(
            ZenCODEHeadlessJSONLProtocol.record(for: .toolCallCompleted(Self.bareCall, result), runID: "run")
        )
        #expect(!record.compactString().contains("verification"))
    }

    @Test(arguments: [ChatTurnOrigin.app, .local])
    func theSessionLogNeverHoldsTheEvidence(origin: ChatTurnOrigin) async {
        let reducer = ChatSessionStateReducer(
            sessionID: "s", workingDirectory: FileManager.default.temporaryDirectory, defaultOrigin: origin
        )
        await reducer.presentToolCallCompleted(Self.bareCall, result: Self.verifiedResult)
        let results = await reducer.snapshot.log.compactMap { entry -> DirectAgentToolResult? in
            guard case let .toolCallCompleted(_, result) = entry.kind else { return nil }
            return result
        }
        #expect(results.map(\.verification) == [nil])
        #expect(results.map(\.elapsed) == [.seconds(1)])
    }
}
