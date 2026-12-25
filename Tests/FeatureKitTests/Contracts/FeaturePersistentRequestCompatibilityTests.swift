//
//  FeaturePersistentRequestCompatibilityTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import FeatureKit
import Foundation
import Testing
import ToolCore

@Suite
struct FeaturePersistentRequestCompatibilityTests {
    private static let requestID = UUID(uuidString: "A40E5E3E-883C-439A-825E-BB87C6E3A34C")!

    private struct ContextProbeTool: FeatureTool {
        struct Input: Decodable, Sendable {}

        static let name = "sample.context"
        static let description = "Reports what the host told the invocation."
        static let inputSchema = "{}"
        static let presentation = ToolPresentationDefinition(title: "Context", action: "Read", kind: .read)

        func run(_ input: Input, context: FeatureContext) async throws -> String {
            context.eventStreamID?.uuidString ?? "\(context.hostAcceptsEvents)"
        }
    }

    @Test
    func legacyInvokeFrameIsUnchanged() throws {
        let wire = #"{"id":"A40E5E3E-883C-439A-825E-BB87C6E3A34C","operation":"invoke","toolName":"sample.run","inputData":"e30="}"#
        let bytes = Data(wire.utf8)
        let request = try JSONDecoder().decode(FeaturePersistentRequest.self, from: bytes)
        #expect(request.hostGatedToolName == nil)
        #expect(request.hostAcceptsEvents == nil)
        #expect(request.eventStreamID == nil)
        #expect(request.inputData == Data("{}".utf8))
        let reencoded = try JSONEncoder().encode(request)
        let original = try #require(JSONSerialization.jsonObject(with: bytes) as? NSDictionary)
        let roundTrip = try #require(JSONSerialization.jsonObject(with: reencoded) as? NSDictionary)
        #expect(original == roundTrip)
    }

    @Test
    func requestsBuiltWithTheExistingInitializersEncodeByteForByteAsBefore() throws {
        let plain = FeaturePersistentRequest(
            id: Self.requestID,
            operation: .invoke,
            toolName: "sample.run",
            inputData: Data("{}".utf8)
        )
        let gated = FeaturePersistentRequest(
            id: Self.requestID,
            operation: .invoke,
            toolName: "sample.run",
            inputData: Data("{}".utf8),
            hostGatedToolName: "desktop.run"
        )
        let shutdown = FeaturePersistentRequest(id: Self.requestID, operation: .shutdown)
        let cancel = FeaturePersistentRequest(id: Self.requestID, operation: .cancel)

        #expect(
            String(decoding: try FeatureProcessProtocol.renderJSON(plain), as: UTF8.self)
                == #"{"id":"A40E5E3E-883C-439A-825E-BB87C6E3A34C","inputData":"e30=","operation":"invoke","toolName":"sample.run"}"#
        )
        #expect(
            String(decoding: try FeatureProcessProtocol.renderJSON(gated), as: UTF8.self)
                == #"{"hostGatedToolName":"desktop.run","id":"A40E5E3E-883C-439A-825E-BB87C6E3A34C","inputData":"e30=","operation":"invoke","toolName":"sample.run"}"#
        )
        #expect(
            String(decoding: try FeatureProcessProtocol.renderJSON(shutdown), as: UTF8.self)
                == #"{"id":"A40E5E3E-883C-439A-825E-BB87C6E3A34C","operation":"shutdown"}"#
        )
        #expect(
            String(decoding: try FeatureProcessProtocol.renderJSON(cancel), as: UTF8.self)
                == #"{"id":"A40E5E3E-883C-439A-825E-BB87C6E3A34C","operation":"cancel"}"#
        )
    }

    @Test
    func hostAcceptsEventsIsOmittedWhenNil() throws {
        let request = FeaturePersistentRequest(
            id: Self.requestID,
            operation: .invoke,
            toolName: "sample.run",
            inputData: Data("{}".utf8),
            hostGatedToolName: nil,
            hostAcceptsEvents: nil
        )
        let object = try #require(
            JSONSerialization.jsonObject(with: FeatureProcessProtocol.renderJSON(request)) as? [String: Any]
        )

        #expect(request.hostAcceptsEvents == nil)
        #expect(object["hostAcceptsEvents"] == nil)
        #expect(object["hostGatedToolName"] == nil)
        #expect(
            String(decoding: try FeatureProcessProtocol.renderJSON(request), as: UTF8.self)
                == #"{"id":"A40E5E3E-883C-439A-825E-BB87C6E3A34C","inputData":"e30=","operation":"invoke","toolName":"sample.run"}"#
        )
    }

    @Test(arguments: [true, false])
    func hostAcceptsEventsRoundTripsWhenSet(value: Bool) throws {
        let request = FeaturePersistentRequest(
            id: Self.requestID,
            operation: .invoke,
            toolName: "sample.run",
            inputData: Data("{}".utf8),
            hostGatedToolName: "desktop.run",
            hostAcceptsEvents: value
        )
        let bytes = try FeatureProcessProtocol.renderJSON(request)
        let object = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        let decoded = try JSONDecoder().decode(FeaturePersistentRequest.self, from: bytes)

        #expect(object["hostAcceptsEvents"] as? Bool == value)
        #expect(decoded.hostAcceptsEvents == value)
        #expect(decoded.hostGatedToolName == "desktop.run")
        #expect(decoded.id == Self.requestID)
        #expect(decoded.toolName == "sample.run")
        #expect(decoded.inputData == Data("{}".utf8))
    }

    @Test
    func streamIdentitySurvivesTransportAndReachesOnlyTheInvocationContext() async throws {
        let streamID = UUID()
        let request = FeaturePersistentRequest(
            operation: .invoke, toolName: ContextProbeTool.name, inputData: Data("{}".utf8),
            hostGatedToolName: nil, hostAcceptsEvents: true, eventStreamID: streamID
        )
        let decoded = try JSONDecoder().decode(
            FeaturePersistentRequest.self, from: FeatureProcessProtocol.renderJSON(request)
        )
        #expect(decoded.eventStreamID == streamID)
        #expect(decoded.inputData == Data("{}".utf8))
        let response = try await FeatureRunner.persistentResponse(
            to: decoded, tools: [AnyFeatureTool(ContextProbeTool())], environment: [:]
        )
        #expect(String(decoding: response, as: UTF8.self).contains(streamID.uuidString))
    }

    @Test
    func featureContextDefaultsHostAcceptsEventsToFalse() {
        let plain = FeatureContext(environment: [:])
        let gated = FeatureContext(environment: [:], hostGatedToolName: "desktop.run")
        let accepting = FeatureContext(environment: [:], hostGatedToolName: nil, hostAcceptsEvents: true)

        #expect(!plain.hostAcceptsEvents)
        #expect(!gated.hostAcceptsEvents)
        #expect(gated.hostGatedToolName == "desktop.run")
        #expect(accepting.hostAcceptsEvents)
        #expect(accepting.hostGatedToolName == nil)
    }

    @Test(arguments: [
        (nil as Bool?, "false"),
        (false as Bool?, "false"),
        (true as Bool?, "true"),
    ])
    func persistentInvocationLearnsWhetherTheHostAcceptsEvents(requested: Bool?, expected: String) async throws {
        let request = FeaturePersistentRequest(
            operation: .invoke,
            toolName: ContextProbeTool.name,
            inputData: Data("{}".utf8),
            hostGatedToolName: nil,
            hostAcceptsEvents: requested
        )

        let response = try await FeatureRunner.persistentResponse(
            to: request,
            tools: [AnyFeatureTool(ContextProbeTool())],
            environment: [:]
        )

        #expect(String(decoding: response, as: UTF8.self) == #"{"ok":true,"output":"\#(expected)"}"# + "\n")
    }
}
