//
//  ACPV2ProtocolTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//
//  Version negotiation, the ACP v2 handshake, and the dispatch of a v2
//  connection.
//

import Foundation
import Testing
import ToolCore
@testable import ZenCODECore
@testable import ZenCODERuntime

private func makeV2Bridge(
    transport: ACPWireRecordingTransport,
    setupRequired: Bool = false
) throws -> ZenCODEACPBridge {
    ZenCODEACPBridge(
        configuration: try AgentConfiguration(
            hostedModelID: "test-model",
            availableModels: [
                AgentSettingsModelManifest(id: "test-model", kind: .remoteAPI, modelID: "local/test-model")
            ],
            runMode: .acp,
            workingDirectory: FileManager.default.temporaryDirectory
        ),
        writer: ACPWriter(sink: transport.sink),
        setupRequired: setupRequired
    )
}

private extension ZenCODEACPBridge {
    func initialize(
        _ id: Int,
        version: Int = 2,
        capabilities: String = "{}"
    ) async {
        await handleLine("""
        {"jsonrpc":"2.0","id":\(id),"method":"initialize","params":{"protocolVersion":\(version),\
        "capabilities":\(capabilities),"info":{"name":"client","version":"1"}}}
        """)
    }

    func call(_ id: Int, _ method: String, params: String = "{}") async {
        await handleLine(#"{"jsonrpc":"2.0","id":\#(id),"method":"\#(method)","params":\#(params)}"#)
    }

    /// Whether the dispatch of `line` reached a handler that logs out without
    /// suspending first.
    func logsOutWithoutSuspending(_ line: String) async -> Bool {
        let handling = Task.immediate { await self.handleLine(line) }
        let didLogOutAlready = didLogOut
        await handling.value
        return didLogOutAlready
    }
}

private extension ACPWireRecordingTransport {
    func result(id: Int) -> [String: Any]? {
        response(id: id)?["result"] as? [String: Any]
    }

    func protocolVersion(id: Int) -> Int? {
        (result(id: id)?["protocolVersion"] as? NSNumber)?.intValue
    }

    func errorData(id: Int) -> [String: Any]? {
        (response(id: id)?["error"] as? [String: Any])?["data"] as? [String: Any]
    }
}

@Suite
struct ACPV2ProtocolTests {
    private let transport = ACPWireRecordingTransport()
    private static let terminalClient = #"{"auth":{"terminal":{}}}"#

    // MARK: - Negotiation

    @Test(arguments: [
        ("1", 1), ("2", 2), ("3", 2), ("65535", 2), ("2.0", 2)
    ])
    func requestedVersionSelectsTheHighestNotAboveIt(requested: String, selected: Int) async throws {
        let bridge = try makeV2Bridge(transport: transport)
        await bridge.call(1, "initialize", params: """
        {"protocolVersion":\(requested),"info":{"name":"client","version":"1"}}
        """)
        #expect(transport.protocolVersion(id: 1) == selected)
        #expect(await bridge.protocolVersion.rawValue == selected)
    }

    @Test
    func missingVersionSelectsV1() async throws {
        let bridge = try makeV2Bridge(transport: transport)
        await bridge.call(1, "initialize")
        #expect(transport.protocolVersion(id: 1) == 1)
        #expect(transport.result(id: 1)?["agentCapabilities"] != nil)
    }

    @Test(arguments: ["-1", "65536", "1.5", #""2""#, "null", "true", "[2]"])
    func malformedVersionIsInvalid(version: String) async throws {
        let bridge = try makeV2Bridge(transport: transport)
        await bridge.call(1, "initialize", params: #"{"protocolVersion":\#(version)}"#)
        #expect(transport.errorCode(id: 1) == -32602)
    }

    @Test
    func versionBelowTheSupportedOnesIsRefusedWithThem() async throws {
        let bridge = try makeV2Bridge(transport: transport)
        await bridge.initialize(1, version: 0)
        #expect(transport.errorCode(id: 1) == -32022)
        let data = try #require(transport.errorData(id: 1))
        #expect(data["requested"] as? Int == 0)
        #expect(data["supported"] as? [Int] == [1, 2])
    }

    // MARK: - Handshake

    @Test
    func v2HandshakeAnswersInTheV2Shape() async throws {
        let bridge = try makeV2Bridge(transport: transport)
        await bridge.initialize(1, capabilities: """
        {"auth":{"terminal":{}},"elicitation":{"form":{}},"fs":{"readTextFile":true,"writeTextFile":true}}
        """)
        let result = try #require(transport.result(id: 1))
        #expect(Set(result.keys) == ["protocolVersion", "capabilities", "info", "authMethods", "_meta"])

        let info = try #require(result["info"] as? [String: String])
        #expect(info == ["name": "ZenCODE", "title": "ZenCODE", "version": agentVersion])

        let capabilities = try #require(result["capabilities"] as? NSDictionary)
        let empty: [String: Any] = [:]
        #expect(capabilities == [
            "session": [
                "prompt": ["image": empty, "embeddedContext": empty],
                "mcp": ["stdio": empty, "http": empty],
                "delete": empty,
                "additionalDirectories": empty,
                "systemPrompt": empty,
                "options": empty,
                "title": empty
            ] as [String: Any]
        ] as NSDictionary)

        let authMethods = try #require(result["authMethods"] as? NSArray)
        #expect(authMethods == [[
            "methodId": "zencode-setup",
            "name": "Set up ZenCODE",
            "type": "terminal",
            "args": ["--setup"]
        ] as [String: Any]] as NSArray)

        let models = (result["_meta"] as? [String: Any])?["models"] as? [String: Any]
        #expect(models?["currentModelId"] as? String == "test-model")

        #expect(await bridge.clientSupportsFormElicitation)
        // The v1 file system of the client does not exist in v2.
        #expect(await bridge.clientFileSystem == nil)
    }

    @Test(arguments: [
        #"{"protocolVersion":2}"#,
        #"{"protocolVersion":2,"info":null}"#,
        #"{"protocolVersion":2,"info":"client"}"#,
        #"{"protocolVersion":2,"info":{"name":"client"}}"#,
        #"{"protocolVersion":2,"info":{"name":"client","version":2}}"#,
        #"{"protocolVersion":2,"info":{"version":"1"}}"#
    ])
    func v2RequiresTheClientInfo(params: String) async throws {
        let bridge = try makeV2Bridge(transport: transport)
        await bridge.call(1, "initialize", params: params)
        #expect(transport.errorCode(id: 1) == -32602)
        // The connection is not initialized: the client may correct it.
        await bridge.initialize(2)
        #expect(transport.protocolVersion(id: 2) == 2)
    }

    @Test
    func newerVersionIgnoresWhatItCannotRead() async throws {
        let bridge = try makeV2Bridge(transport: transport)
        await bridge.call(1, "initialize", params: #"{"protocolVersion":3,"info":7,"capabilities":[]}"#)
        #expect(transport.protocolVersion(id: 1) == 2)
        #expect((transport.result(id: 1)?["authMethods"] as? [Any])?.isEmpty == true)
    }

    @Test(arguments: [
        "null", "[]", #"{"auth":null}"#, #"{"auth":{"terminal":true}}"#, #"{"auth":{"terminal":null}}"#,
        #"{"_meta":{"terminal-auth":true}}"#
    ])
    func terminalSetupNeedsTheStandardCapability(capabilities: String) async throws {
        let bridge = try makeV2Bridge(transport: transport)
        await bridge.initialize(1, capabilities: capabilities)
        #expect((transport.result(id: 1)?["authMethods"] as? [Any])?.isEmpty == true)
        #expect(await bridge.clientSupportsFormElicitation == false)
    }

    @Test
    func initializeRepeatsUntilAnotherRequestArrives() async throws {
        let bridge = try makeV2Bridge(transport: transport)
        await bridge.initialize(1, capabilities: Self.terminalClient)
        await bridge.initialize(2, version: 1)
        #expect(transport.protocolVersion(id: 2) == 1)
        #expect(await bridge.protocolVersion == .v1)
        await bridge.initialize(3, capabilities: Self.terminalClient)
        #expect(transport.protocolVersion(id: 3) == 2)

        // The ones that fail leave the last one that did not in effect.
        await bridge.initialize(4, version: 0)
        await bridge.call(5, "initialize", params: #"{"protocolVersion":2}"#)
        await bridge.call(6, "initialize")
        #expect(transport.errorCode(id: 4) == -32022)
        #expect(transport.errorCode(id: 5) == -32602)
        #expect(transport.errorCode(id: 6) == -32602)
        #expect(await bridge.protocolVersion == .v2)
        #expect(await bridge.advertisedAuthenticationMethodIDs == ["zencode-setup"])

        // A notification is not a request.
        await bridge.handleLine(#"{"jsonrpc":"2.0","method":"session/cancel","params":{"sessionId":"none"}}"#)
        await bridge.initialize(7)
        #expect(transport.protocolVersion(id: 7) == 2)

        await bridge.call(8, "session/close", params: #"{"sessionId":"none"}"#)
        #expect(transport.result(id: 8)?.isEmpty == true)
        await bridge.initialize(9)
        await bridge.initialize(10, version: 1)
        await bridge.initialize(11, version: 0)
        #expect([9, 10, 11].map { transport.errorCode(id: $0) } == [-32600, -32600, -32600])
        #expect(await bridge.protocolVersion == .v2)
    }

    @Test
    func aConnectionThatServedV1RequestsStaysV1() async throws {
        let bridge = try makeV2Bridge(transport: transport)
        await bridge.call(1, "session/close", params: #"{"sessionId":"none"}"#)
        await bridge.initialize(2, version: 1)
        #expect(transport.protocolVersion(id: 2) == 1)
        // Asked for a later version, it answers with the one it speaks, as an
        // agent that knows only v1 does.
        await bridge.initialize(3)
        #expect(transport.protocolVersion(id: 3) == 1)
        #expect(transport.result(id: 3)?["agentCapabilities"] != nil)
        #expect(await bridge.protocolVersion == .v1)
        await bridge.call(4, "session/set_mode", params: #"{"sessionId":"none","modeId":"default"}"#)
        #expect(transport.errorCode(id: 4) == -32002)
    }

    @Test
    func initializeWithoutAValidIDSelectsNothing() async throws {
        let bridge = try makeV2Bridge(transport: transport)
        let params = #""params":{"protocolVersion":2,"info":{"name":"client","version":"1"}}"#
        await bridge.handleLine(#"{"jsonrpc":"2.0","method":"initialize",\#(params)}"#)
        #expect(transport.messageCount == 0)
        await bridge.handleLine(#"{"jsonrpc":"2.0","id":null,"method":"initialize",\#(params)}"#)
        let message = try #require(transport.decodedMessages.last)
        #expect(message["id"] is NSNull)
        #expect((message["error"] as? [String: Any])?["code"] as? Int == -32600)
        #expect(await bridge.protocolVersion == .v1)
    }

    // MARK: - Dispatch

    @Test
    func v2HasNoMethodItDoesNotAdvertise() async throws {
        let bridge = try makeV2Bridge(transport: transport)
        await bridge.initialize(1, capabilities: Self.terminalClient)
        let methods = [
            "authenticate", "logout", "session/load", "session/set_mode", "session/set_model",
            "auth/status", "tool_call/cancel",
            "_example/unknown"
        ]
        for (index, method) in methods.enumerated() {
            await bridge.call(index + 2, method, params: #"{"sessionId":"none"}"#)
            #expect(transport.errorCode(id: index + 2) == -32601, "\(method)")
        }
        let count = transport.messageCount
        for method in methods + ["session/cancel", "$/cancel_request"] {
            await bridge.handleLine(#"{"jsonrpc":"2.0","method":"\#(method)","params":{"requestId":2}}"#)
        }
        #expect(transport.messageCount == count)
    }

    /// The client can only watch a child session, and cancel what it does. The form
    /// of its id is enough: also of an agent that is gone, or never was.
    @Test(arguments: [
        "session/prompt", "session/resume", "session/close", "session/delete", "session/set_config_option",
        "_zencode/session/set_model", "session/load", "tool_call/cancel", "_example/unknown",
    ])
    func aChildSessionTakesNoRequest(method: String) async throws {
        let bridge = try makeV2Bridge(transport: transport)
        await bridge.initialize(1)
        let id = "none#agent_00000000-0000-0000-0000-00000000000a"
        await bridge.call(2, method, params: #"{"sessionId":"\#(id)","cwd":"/","prompt":[{"type":"text","text":"Hi"}]}"#)
        #expect(transport.errorCode(id: 2) == -32602)
        // A notification has no answer, and a cancellation of nothing no effect.
        await bridge.handleLine(#"{"jsonrpc":"2.0","method":"\#(method)","params":{"sessionId":"\#(id)"}}"#)
        await bridge.handleLine(#"{"jsonrpc":"2.0","method":"session/cancel","params":{"sessionId":"\#(id)"}}"#)
        #expect(transport.messageCount == 2)
        await bridge.call(3, "session/cancel", params: #"{"sessionId":"\#(id)"}"#)
        #expect(transport.result(id: 3)?.isEmpty == true)
    }

    /// v1 reads the id of a session by other names too; in v2 they mean nothing.
    @Test(arguments: ["session_id", "id"])
    func theSessionIDHasOneName(name: String) async throws {
        let bridge = try makeV2Bridge(transport: transport)
        await bridge.initialize(1)
        let ids = ["none", "none#agent_00000000-0000-0000-0000-00000000000a"]
        let methods = [
            "session/close", "session/delete", "session/prompt", "session/set_config_option",
            "_zencode/session/set_model",
        ]
        for (index, method) in methods.enumerated() {
            for (offset, id) in ids.enumerated() {
                let request = 10 * (index + 1) + offset
                await bridge.call(request, method, params: #"{"\#(name)":"\#(id)"}"#)
                #expect(transport.errorCode(id: request) == -32602, "\(method)")
                let error = transport.response(id: request)?["error"] as? [String: Any]
                #expect((error?["message"] as? String)?.contains("sessionId") == true, "\(method)")
            }
        }
    }

    /// The input loop: the lines enter the bridge in the order they arrive, and
    /// their end shuts it down.
    @Test(arguments: ACPProtocolVersion.allCases)
    func theInputLoopServesTheLinesInOrder(version: ACPProtocolVersion) async throws {
        let bridge = try makeV2Bridge(transport: transport)
        await bridge.initialize(1, version: version.rawValue)
        let (lines, input) = AsyncStream.makeStream(of: String.self)
        async let served: Void = bridge.serve(lines)
        input.yield("  ")
        for id in 2...100 {
            input.yield(#" {"jsonrpc":"2.0","id":\#(id),"method":"_example/unknown"} "#)
        }
        await transport.wait { transport.messageCount == 100 }
        input.finish()
        await served
        #expect(transport.decodedMessages.compactMap { $0["id"] as? Int } == Array(1...100))
        #expect(await bridge.isShutDown)
    }

    @Test(arguments: ["null", "1.5", "9007199254740992", "-9007199254740992", "true", "{}", "[1]"])
    func invalidRequestIDIsAnsweredWithNull(id: String) async throws {
        let bridge = try makeV2Bridge(transport: transport)
        await bridge.initialize(1)
        await bridge.handleLine(
            #"{"jsonrpc":"2.0","id":\#(id),"method":"session/close","params":{"sessionId":"none"}}"#
        )
        #expect(transport.messageCount == 2)
        let message = try #require(transport.decodedMessages.last)
        #expect(message["id"] is NSNull)
        #expect((message["error"] as? [String: Any])?["code"] as? Int == -32600)
    }

    @Test
    func validRequestIDKeepsItsValueAndType() async throws {
        let bridge = try makeV2Bridge(transport: transport)
        await bridge.initialize(1)
        for id in [#""1""#, #""""#, "0", "-9007199254740991", "9007199254740991"] {
            await bridge.handleLine(
                #"{"jsonrpc":"2.0","id":\#(id),"method":"session/close","params":{"sessionId":"none"}}"#
            )
        }
        let ids = transport.decodedMessages.dropFirst().map { $0["id"] }
        #expect(ids.compactMap { $0 as? String } == ["1", ""])
        #expect(ids.compactMap { $0 as? Int } == [0, -9_007_199_254_740_991, 9_007_199_254_740_991])
    }

    @Test(arguments: [
        "[]",
        #"{"jsonrpc":"2.0"}"#,
        #"{"id":1,"result":{}}"#,
        #"{"jsonrpc":"2.0","method":5}"#,
        #"{"method":"session/cancel"}"#
    ])
    func messageThatIsNoRequestIsAnsweredWithNull(line: String) async throws {
        let bridge = try makeV2Bridge(transport: transport)
        await bridge.initialize(1)
        await bridge.handleLine(line)
        #expect(transport.messageCount == 2)
        let message = try #require(transport.decodedMessages.last)
        #expect(message["id"] is NSNull)
        #expect((message["error"] as? [String: Any])?["code"] as? Int == -32600)
    }

    @Test
    func answersThatNoRequestWaitsForAreIgnored() async throws {
        let bridge = try makeV2Bridge(transport: transport)
        await bridge.initialize(1)
        await bridge.handleLine(#"{"jsonrpc":"2.0","id":7,"result":{}}"#)
        await bridge.handleLine(#"{"jsonrpc":"2.0","id":null,"error":{"code":-32700,"message":"?"}}"#)
        #expect(transport.messageCount == 1)
    }

    @Test
    func paramsMustBeAnObject() async throws {
        let bridge = try makeV2Bridge(transport: transport)
        await bridge.initialize(1)
        await bridge.call(2, "session/close", params: "[]")
        await bridge.call(3, "session/close", params: "null")
        #expect(transport.errorCode(id: 2) == -32602)
        // Without parameters there is no session to close.
        #expect(transport.errorCode(id: 3) == -32602)
    }

    @Test
    func clientAnswersReachTheRequestThatWaits() async throws {
        let bridge = try makeV2Bridge(transport: transport)
        await bridge.initialize(1)
        let writer = await bridge.writer
        let request = Task { try await writer.request(method: "elicitation/create", params: .object([:])) }
        await transport.wait { transport.messageCount == 2 }
        await bridge.handleLine(#"{"jsonrpc":"2.0","id":1,"result":{"action":"cancel"}}"#)
        #expect(try await request.value == .object(["action": .string("cancel")]))
    }

    @Test
    func dispatchReachesTheHandlerWithoutSuspending() async throws {
        let bridge = try makeV2Bridge(transport: transport)
        await bridge.initialize(1, capabilities: Self.terminalClient)
        #expect(await bridge.logsOutWithoutSuspending(#"{"jsonrpc":"2.0","id":2,"method":"auth/logout"}"#))
        #expect(transport.result(id: 2)?.isEmpty == true)
    }

    // MARK: - Authentication

    @Test
    func connectionWithoutMethodsHasNoAuthentication() async throws {
        let bridge = try makeV2Bridge(transport: transport)
        await bridge.initialize(1)
        await bridge.call(2, "auth/login", params: #"{"methodId":"zencode-setup"}"#)
        await bridge.call(3, "auth/logout")
        #expect(transport.errorCode(id: 2) == -32601)
        #expect(transport.errorCode(id: 3) == -32601)
        #expect(await bridge.didLogOut == false)
    }

    @Test
    func terminalMethodIsNeverALogin() async throws {
        let bridge = try makeV2Bridge(transport: transport)
        await bridge.initialize(1, capabilities: Self.terminalClient)
        await bridge.call(2, "auth/login", params: #"{"methodId":"zencode-setup"}"#)
        await bridge.call(3, "auth/login", params: #"{"methodId":"zencode-client-compatibility"}"#)
        await bridge.call(4, "auth/login")
        #expect([2, 3, 4].map { transport.errorCode(id: $0) } == [-32602, -32602, -32602])
    }

    @Test
    func logoutRequiresAuthenticationOnTheConnection() async throws {
        let bridge = try makeV2Bridge(transport: transport)
        await bridge.initialize(1, capabilities: Self.terminalClient)
        await bridge.call(2, "auth/logout")
        await bridge.call(3, "auth/logout")
        #expect(transport.result(id: 2)?.isEmpty == true)
        #expect(transport.result(id: 3)?.isEmpty == true)

        let gated = ["session/new", "session/resume", "session/prompt", "_zencode/model/preload"]
        for (index, method) in gated.enumerated() {
            await bridge.call(index + 4, method, params: #"{"sessionId":"none"}"#)
            #expect(transport.errorCode(id: index + 4) == -32000, "\(method)")
        }
        // A session can still be closed.
        await bridge.call(10, "session/close", params: #"{"sessionId":"none"}"#)
        #expect(transport.result(id: 10)?.isEmpty == true)
    }

    @Test
    func setupRequiredIsAnsweredInV2Too() async throws {
        let bridge = try makeV2Bridge(transport: transport, setupRequired: true)
        await bridge.initialize(1, capabilities: Self.terminalClient)
        #expect((transport.result(id: 1)?["authMethods"] as? [Any])?.count == 1)
        await bridge.call(2, "session/new", params: #"{"cwd":"/"}"#)
        #expect(transport.errorCode(id: 2) == -32000)
    }

    @Test
    func nothingIsAnsweredAfterShutdown() async throws {
        let bridge = try makeV2Bridge(transport: transport)
        await bridge.initialize(1, capabilities: Self.terminalClient)
        await bridge.shutdown()
        let count = transport.messageCount
        for (index, method) in ["initialize", "auth/logout", "session/new", "session/prompt"].enumerated() {
            await bridge.call(index + 2, method, params: #"{"protocolVersion":2}"#)
        }
        #expect(transport.messageCount == count)
    }
}
