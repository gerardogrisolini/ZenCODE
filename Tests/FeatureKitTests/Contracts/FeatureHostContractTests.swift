//
//  FeatureHostContractTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//
//  The host contract, the preflight, and the verification evidence of a feature
//  tool, from its declaration to the wire.
//

import FeatureKit
import Foundation
import Testing
import ToolCore

@Suite
struct FeatureHostContractTests {
    private struct Input: Decodable, Sendable {
        let target: String
    }

    private struct PreflightError: LocalizedError {
        var errorDescription: String? { "The target is not allowed." }
    }

    /// Requires a preflight; invoking it is an error the tests would see.
    private struct GatedTool: FeatureTool {
        static let name = "sample.gated"
        static let description = "D"
        static let inputSchema = "{}"
        static let presentation = ToolPresentationDefinition(title: "Gated", action: "Run", kind: .read)
        static let hostContract: ToolHostContract? = ToolHostContract(requiresPreflight: true)

        func preflight(_ input: Input, context: FeatureContext) async throws -> FeatureToolPreflight {
            guard input.target != "forbidden" else { throw PreflightError() }
            return FeatureToolPreflight(
                authorization: .operation(
                    title: "Sample",
                    command: "run \(input.target) in \(context.workingDirectory.path)",
                    destructive: true
                ),
                liveFrames: FeatureLiveFrameUse(requiresActiveCapture: true, mayChangeFrames: false)
            )
        }

        func run(_: Input, context _: FeatureContext) async throws -> String {
            throw PreflightError()
        }
    }

    private struct PlainTool: FeatureTool {
        static let name = "sample.plain"
        static let description = "D"
        static let inputSchema = "{}"
        static let presentation = ToolPresentationDefinition(title: "Plain", action: "Run", kind: .read)

        func run(_: Input, context _: FeatureContext) async throws -> String { "ok" }
    }

    private struct VerifiedOutput: Encodable, Sendable, FeatureInvocationVerificationProviding {
        let text: String
        var featureInvocationVerification: FeatureInvocationVerification? {
            text == "unknown"
                ? nil
                : FeatureInvocationVerification(invocation: "check \(text)", succeeded: true, summary: "passed")
        }
    }

    private struct VerifyingTool: FeatureTool {
        static let name = "sample.verify"
        static let description = "D"
        static let inputSchema = "{}"
        static let presentation = ToolPresentationDefinition(title: "Verify", action: "Run", kind: .read)

        func run(_ input: Input, context _: FeatureContext) async throws -> VerifiedOutput {
            VerifiedOutput(text: input.target)
        }
    }

    private static let tools = [AnyFeatureTool(GatedTool()), AnyFeatureTool(PlainTool()), AnyFeatureTool(VerifyingTool())]

    private static func respond(
        _ operation: FeaturePersistentRequest.Operation,
        _ toolName: String,
        _ input: String
    ) async throws -> String {
        let request = FeaturePersistentRequest(
            operation: operation,
            toolName: toolName,
            workingDirectoryPath: "/tmp/work",
            inputData: Data(input.utf8)
        )
        return String(
            decoding: try await FeatureRunner.persistentResponse(to: request, tools: tools, environment: [:]),
            as: UTF8.self
        )
    }

    // MARK: - Contract

    @Test
    func theContractFlowsFromTheToolToItsDescriptors() throws {
        let gated = AnyFeatureTool(GatedTool()).descriptor
        #expect(gated.hostContract == GatedTool.hostContract)
        #expect(gated.toolDescriptor.hostContract == GatedTool.hostContract)
        #expect(
            FeatureToolDescriptor(toolDescriptor: gated.toolDescriptor, presentation: GatedTool.presentation) == gated
        )
        let wire = try FeatureProcessProtocol.renderJSON(FeatureListToolsResponse(tools: [gated]))
        #expect(try JSONDecoder().decode(FeatureListToolsResponse.self, from: wire).tools == [gated])
    }

    @Test
    func aToolWithoutContractListsNoContractField() throws {
        let descriptor = AnyFeatureTool(PlainTool()).descriptor
        let object = try #require(
            JSONSerialization.jsonObject(with: FeatureProcessProtocol.renderJSON(descriptor)) as? [String: Any]
        )
        #expect(descriptor.hostContract == nil)
        #expect(Set(object.keys) == ["name", "description", "inputSchema", "presentation"])
    }

    @Test
    func anUnreadableContractRequiresAPreflightAndDoesNotFailTheToolList() throws {
        let wire = Data((#"{"tools":[{"name":"a","description":"D","inputSchema":"{}","hostContract":[1]},"#
            + #"{"name":"b","description":"D","inputSchema":"{}"}]}"#).utf8)
        let tools = try JSONDecoder().decode(FeatureListToolsResponse.self, from: wire).tools
        #expect(tools.map(\.name) == ["a", "b"])
        #expect(tools.map(\.hostContract) == [ToolHostContract(requiresPreflight: true), nil])
    }

    // MARK: - Preflight

    @Test
    func thePreflightAnswersWithoutRunningTheTool() async throws {
        #expect(
            try await Self.respond(.preflight, "sample.gated", #"{"target":"x"}"#)
                == #"{"ok":true,"preflight":{"authorization":{"command":"run x in /tmp/work","destructive":true,"#
                + #""kind":"operation","title":"Sample"},"liveFrames":{"mayChangeFrames":false,"requiresActiveCapture":true}}}"#
        )
        #expect(
            try await Self.respond(.preflight, "sample.plain", #"{"target":"x"}"#) == #"{"ok":true,"preflight":{}}"#
        )
    }

    @Test
    func aFailedPreflightAnswersWithTheErrorOfTheFeature() async throws {
        #expect(
            try await Self.respond(.preflight, "sample.gated", #"{"target":"forbidden"}"#)
                == #"{"error":"The target is not allowed.","ok":false}"#
        )
        for (tool, input) in [("sample.gated", "{}"), ("sample.missing", "{}")] {
            let response = try JSONDecoder().decode(
                FeaturePreflightResponse.self,
                from: Data(try await Self.respond(.preflight, tool, input).utf8)
            )
            #expect(!response.ok)
            #expect(response.preflight == nil)
            #expect(response.error?.isEmpty == false)
        }
    }

    @Test
    func theOneShotCommandIsRecognizedOutsideTheInvocationCommands() {
        let arguments = ["--preflight", "sample.gated", "--working-directory", "/tmp/work"]
        let command = FeatureProcessProtocol.preflightCommand(arguments: arguments)
        #expect(command?.toolName == "sample.gated")
        #expect(command?.workingDirectory?.path == "/tmp/work")
        #expect(FeatureProcessProtocol.preflightCommand(arguments: ["--preflight"]) == nil)
        #expect(FeatureProcessProtocol.preflightCommand(arguments: ["--invoke", "--preflight"]) == nil)
        guard case .usage = FeatureProcessProtocol.parse(arguments: arguments) else {
            Issue.record("`Command` must not know the preflight.")
            return
        }
    }

    @Test
    func thePersistentRequestNamesTheOperation() throws {
        let id = try #require(UUID(uuidString: "A40E5E3E-883C-439A-825E-BB87C6E3A34C"))
        let request = FeaturePersistentRequest(
            id: id, operation: .preflight, toolName: "sample.gated", workingDirectoryPath: "/w", inputData: Data("{}".utf8)
        )
        #expect(
            String(decoding: try FeatureProcessProtocol.renderJSON(request), as: UTF8.self)
                == #"{"id":"A40E5E3E-883C-439A-825E-BB87C6E3A34C","inputData":"e30=","operation":"preflight","#
                + #""toolName":"sample.gated","workingDirectoryPath":"/w"}"#
        )
    }

    /// The host must not read a request it cannot show as "nothing to ask".
    @Test(arguments: [
        #"{"authorization":{"kind":"future","command":"c"}}"#,
        #"{"authorization":{"command":"c"}}"#,
        #"{"authorization":"operation"}"#,
        #"{"authorization":{"kind":"shellCommand","command":"  "}}"#,
        #"{"authorization":{"kind":"operation","title":"T","command":"c"}}"#,
        #"{"authorization":{"kind":"operation","title":"","command":"c","destructive":false}}"#,
        #"{"liveFrames":{"mayChangeFrames":true}}"#
    ])
    func anUnreadablePreflightDoesNotDecode(json: String) {
        #expect(throws: DecodingError.self) {
            _ = try JSONDecoder().decode(FeatureToolPreflight.self, from: Data(json.utf8))
        }
    }

    @Test
    func everyAuthorizationSurvivesTheWire() throws {
        for authorization in [
            FeatureToolAuthorization.operation(title: "T", command: "c", destructive: false),
            .shellCommand(command: "ls -l")
        ] {
            let preflight = FeatureToolPreflight(authorization: authorization)
            let wire = try FeatureProcessProtocol.renderJSON(FeaturePreflightResponse(preflight: preflight))
            #expect(try JSONDecoder().decode(FeaturePreflightResponse.self, from: wire).preflight == preflight)
        }
    }

    // MARK: - Spec tools

    private static func sampleSpec(mutating: Bool) -> FeatureToolSpec {
        FeatureToolSpec(
            name: "sample.write", description: "D", mutating: mutating,
            title: "Sample", action: "Write", kind: .other
        )
    }

    private struct MutatingSpecTool: FeatureSpecTool {
        static let spec = sampleSpec(mutating: true)

        func run(_: FeatureArguments, context _: FeatureContext) async throws -> String { "ok" }
    }

    private struct ReadingSpecTool: FeatureSpecTool {
        static let spec = sampleSpec(mutating: false)

        func run(_: FeatureArguments, context _: FeatureContext) async throws -> String { "ok" }
    }

    /// The model writes `confirm` itself: only the host's request is consent.
    @Test
    func aMutatingSpecToolAsksForTheUsersApproval() async throws {
        let arguments = Data(#"{"title":"a/b","number":3,"confirm":true}"#.utf8)
        let context = FeatureContext(workingDirectory: URL(fileURLWithPath: "/tmp/work"), environment: [:])

        let mutating = AnyFeatureTool(MutatingSpecTool())
        #expect(mutating.descriptor.hostContract == ToolHostContract(requiresPreflight: true))
        #expect(
            try await mutating.preflight(inputData: arguments, context: context) == FeatureToolPreflight(
                authorization: .operation(
                    title: "Sample", command: #"sample.write {"number":3,"title":"a/b"}"#, destructive: true
                )
            )
        )

        let reading = AnyFeatureTool(ReadingSpecTool())
        #expect(reading.descriptor.hostContract == nil)
        #expect(try await reading.preflight(inputData: arguments, context: context) == FeatureToolPreflight())
    }

    @Test
    func aToolWithoutSpecAsksForApprovalWithTheSameCommand() throws {
        let arguments = FeatureArguments(["to": .array([.string("a@b.c")]), "action": .string("send"), "confirm": .bool(true)])

        #expect(
            try FeatureToolPreflight.approval(ofTool: "sample.mail", title: "Mail", arguments: arguments)
                == FeatureToolPreflight(
                    authorization: .operation(
                        title: "Mail", command: #"sample.mail {"action":"send","to":["a@b.c"]}"#, destructive: true
                    )
                )
        )
    }

    // MARK: - Verification

    @Test
    func theVerificationTravelsInTheInvocationEnvelope() async throws {
        #expect(
            try await Self.respond(.invoke, "sample.verify", #"{"target":"all"}"#)
                == #"{"ok":true,"output":{"text":"all"},"#
                + #""verification":{"invocation":"check all","succeeded":true,"summary":"passed"}}"# + "\n"
        )
        #expect(
            try await Self.respond(.invoke, "sample.verify", #"{"target":"unknown"}"#)
                == #"{"ok":true,"output":{"text":"unknown"}}"# + "\n"
        )
    }

    @Test
    func anEnvelopeWithoutEvidenceIsUnchanged() throws {
        let output = Data(#""ok""#.utf8)
        let attachment = FeatureInvocationAttachment(path: "/a.png", kind: .image)
        #expect(
            String(decoding: try FeatureProcessProtocol.renderSuccess(outputData: output, attachments: []), as: UTF8.self)
                == #"{"ok":true,"output":"ok"}"# + "\n"
        )
        #expect(
            String(
                decoding: try FeatureProcessProtocol.renderSuccess(outputData: output, attachments: [attachment]),
                as: UTF8.self
            ) == #"{"ok":true,"output":"ok","attachments":[{"kind":"image","path":"/a.png"}]}"# + "\n"
        )
    }
}
