//
//  ACPTerminalAuthenticationTests.swift
//  ZenCODETests
//
//  Negotiation of the ACP `terminal` authentication method: the standard
//  `clientCapabilities.auth.terminal`, the `_meta.terminal-auth` extension of
//  earlier clients, which the standard field overrides, and the launch the
//  advertised `args` produce (see `ZenCODESetupCommandTests`).
//

import Foundation
import Synchronization
import Testing
@testable import ZenCODECore

private final class TerminalAuthenticationTransport: Sendable {
    private let messages = Mutex<[Data]>([])

    var sink: ACPWriter.Sink {
        { [self] data in
            messages.withLock { $0.append(data) }
        }
    }

    func response(id: Int) -> [String: Any]? {
        let rawMessages = messages.withLock { $0 }
        for data in rawMessages {
            guard let message = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  (message["id"] as? NSNumber)?.intValue == id else {
                continue
            }
            return message
        }
        return nil
    }

    func authMethods(id: Int) -> [[String: Any]]? {
        (response(id: id)?["result"] as? [String: Any])?["authMethods"] as? [[String: Any]]
    }

    func errorCode(id: Int) -> Int? {
        ((response(id: id)?["error"] as? [String: Any])?["code"] as? NSNumber)?.intValue
    }
}

private func makeTerminalAuthenticationBridge(
    transport: TerminalAuthenticationTransport,
    setupRequired: Bool = false
) throws -> ZenCODEACPBridge {
    let configuration = try AgentConfiguration(
        hostedModelID: "test-model",
        availableModels: [],
        runMode: .acp,
        workingDirectory: FileManager.default.temporaryDirectory
    )
    return ZenCODEACPBridge(
        configuration: configuration,
        writer: ACPWriter(sink: transport.sink),
        setupRequired: setupRequired
    )
}

private func initializeParams(
    clientCapabilities: [String: Any]
) -> [String: Any] {
    ["clientCapabilities": clientCapabilities]
}

private func methodIDs(_ capabilities: [String: Any]) -> [String?] {
    ZenCODEACPBridge
        .authenticationMethods(from: initializeParams(clientCapabilities: capabilities))
        .map { $0["id"] as? String }
}

private let agentMethodID = "zencode-client-compatibility"
private let terminalMethodID = "zencode-setup"

private func terminalMethod(_ capabilities: [String: Any]) -> [String: Any]? {
    ZenCODEACPBridge
        .authenticationMethods(from: initializeParams(clientCapabilities: capabilities))
        .first { $0["id"] as? String == terminalMethodID }
}

@Suite
struct ACPTerminalAuthenticationTests {
    // MARK: - Standard field

    @Test
    func standardTerminalCapabilityOffersTheTerminalSetupMethod() throws {
        let capabilities: [String: Any] = ["auth": ["terminal": true] as [String: Any]]

        // The agent method keeps its place first, as for any client with `auth`.
        #expect(methodIDs(capabilities) == [agentMethodID, terminalMethodID])
        let method = try #require(terminalMethod(capabilities))
        #expect(method["type"] as? String == "terminal")
        #expect(method["name"] as? String == "Set up ZenCODE")
        #expect(method["args"] as? [String] == ["--setup"])
        #expect(method["args"] as? [String] == [ZenCODESetupCommand.option])
        // No command and no environment: the client derives the command from
        // its own configuration, and the setup needs no variable.
        #expect(Set(method.keys) == ["id", "name", "type", "args"])
    }

    @Test
    func standardFalseOffersNoTerminalMethodEvenWithTheExtension() {
        let capabilities: [String: Any] = [
            "auth": ["terminal": false] as [String: Any],
            "_meta": ["terminal-auth": true] as [String: Any]
        ]

        #expect(methodIDs(capabilities) == [agentMethodID])
        #expect(methodIDs(["auth": ["terminal": false] as [String: Any]]) == [agentMethodID])
    }

    @Test
    func standardTrueWinsOverAnExtensionSetToFalse() {
        let capabilities: [String: Any] = [
            "auth": ["terminal": true] as [String: Any],
            "_meta": ["terminal-auth": false] as [String: Any]
        ]

        #expect(methodIDs(capabilities) == [agentMethodID, terminalMethodID])
    }

    @Test
    func aPresentButInvalidStandardFieldIsNotTerminalSupportAndBlocksTheExtension() {
        let invalidValues: [Any] = ["true", 1, [true], ["terminal": true] as [String: Any]]
        for value in invalidValues {
            let withExtension: [String: Any] = [
                "auth": ["terminal": value] as [String: Any],
                "_meta": ["terminal-auth": true] as [String: Any]
            ]
            #expect(methodIDs(withExtension) == [agentMethodID], "\(value)")
            #expect(methodIDs(["auth": ["terminal": value] as [String: Any]]) == [agentMethodID], "\(value)")
        }
    }

    // MARK: - Earlier clients

    @Test
    func theExtensionAloneKeepsOfferingTheSameTerminalSetupMethod() throws {
        let extensionOnly: [String: Any] = ["_meta": ["terminal-auth": true] as [String: Any]]
        let standard: [String: Any] = ["auth": ["terminal": true] as [String: Any]]

        // No `auth` capability: only the terminal method, as before.
        #expect(methodIDs(extensionOnly) == [terminalMethodID])
        let earlier = try #require(terminalMethod(extensionOnly))
        let current = try #require(terminalMethod(standard))
        #expect(NSDictionary(dictionary: earlier).isEqual(to: current))
    }

    @Test
    func theExtensionIsUsedWhenTheStandardFieldIsAbsentOrNull() {
        let extensionTrue: [String: Any] = ["terminal-auth": true]

        // `auth` without `terminal`, with `terminal: null`, or not an object.
        #expect(methodIDs(["auth": [:] as [String: Any], "_meta": extensionTrue])
            == [agentMethodID, terminalMethodID])
        #expect(methodIDs(["auth": ["terminal": NSNull()] as [String: Any], "_meta": extensionTrue])
            == [agentMethodID, terminalMethodID])
        #expect(methodIDs(["auth": true, "_meta": extensionTrue])
            == [agentMethodID, terminalMethodID])
        // Without the extension they offer no terminal method.
        #expect(methodIDs(["auth": [:] as [String: Any]]) == [agentMethodID])
        #expect(methodIDs(["auth": ["terminal": NSNull()] as [String: Any]]) == [agentMethodID])
        #expect(methodIDs(["auth": true]) == [agentMethodID])
    }

    @Test
    func theExtensionMustStillBeTheBooleanTrue() {
        for value in [false, "true", 1, NSNull()] as [Any] {
            #expect(methodIDs(["_meta": ["terminal-auth": value] as [String: Any]]).isEmpty, "\(value)")
        }
    }

    // MARK: - Both declared, neither declared

    @Test
    func declaringBothAdvertisesOneTerminalMethod() {
        let capabilities: [String: Any] = [
            "auth": ["terminal": true] as [String: Any],
            "_meta": ["terminal-auth": true] as [String: Any]
        ]

        #expect(methodIDs(capabilities) == [agentMethodID, terminalMethodID])
    }

    @Test
    func noDeclarationAdvertisesNoMethod() {
        #expect(ZenCODEACPBridge.authenticationMethods(from: [:]).isEmpty)
        #expect(ZenCODEACPBridge.authenticationMethods(from: ["clientCapabilities": [:] as [String: Any]]).isEmpty)
        #expect(ZenCODEACPBridge.authenticationMethods(from: ["clientCapabilities": "auth"]).isEmpty)
        #expect(methodIDs(["terminal": true, "fs": ["readTextFile": true] as [String: Any]]).isEmpty)
    }

    // MARK: - Through the wire

    @Test
    func initializeAdvertisesTheTerminalMethodToAStandardClient() async throws {
        let transport = TerminalAuthenticationTransport()
        let bridge = try makeTerminalAuthenticationBridge(transport: transport)

        await bridge.handleLine(
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1,"clientCapabilities":{"auth":{"terminal":true}}}}"#
        )

        let methods = try #require(transport.authMethods(id: 1))
        #expect(methods.map { $0["id"] as? String } == [agentMethodID, terminalMethodID])
        #expect(methods.last?["type"] as? String == "terminal")
        #expect(methods.last?["args"] as? [String] == ["--setup"])
    }

    @Test
    func aBridgeAwaitingSetupOffersTheTerminalMethodToAStandardClient() async throws {
        let transport = TerminalAuthenticationTransport()
        let bridge = try makeTerminalAuthenticationBridge(transport: transport, setupRequired: true)

        await bridge.handleLine(
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1,"clientCapabilities":{"auth":{"terminal":true}}}}"#
        )

        let methods = try #require(transport.authMethods(id: 1))
        #expect(methods.map { $0["id"] as? String } == [agentMethodID, terminalMethodID])
    }

    @Test
    func theTerminalMethodIsNotAcceptedByAuthenticateWhenTheStandardFieldRefusedIt() async throws {
        let transport = TerminalAuthenticationTransport()
        let bridge = try makeTerminalAuthenticationBridge(transport: transport)

        await bridge.handleLine(
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1,"clientCapabilities":{"auth":{"terminal":false},"_meta":{"terminal-auth":true}}}}"#
        )
        await bridge.handleLine(
            #"{"jsonrpc":"2.0","id":2,"method":"authenticate","params":{"methodId":"zencode-setup"}}"#
        )

        let methods = try #require(transport.authMethods(id: 1))
        #expect(methods.map { $0["id"] as? String } == [agentMethodID])
        // Never advertised to this client: an invalid-params error.
        #expect(transport.errorCode(id: 2) == -32602)
    }

    @Test
    func aClientWithoutAnyDeclarationGetsNoTerminalMethodOnTheWire() async throws {
        let transport = TerminalAuthenticationTransport()
        let bridge = try makeTerminalAuthenticationBridge(transport: transport)

        await bridge.handleLine(
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1,"clientCapabilities":{"terminal":true}}}"#
        )
        await bridge.handleLine(
            #"{"jsonrpc":"2.0","id":2,"method":"authenticate","params":{"methodId":"zencode-setup"}}"#
        )

        let methods = try #require(transport.authMethods(id: 1))
        #expect(methods.isEmpty)
        #expect(transport.errorCode(id: 2) == -32602)
    }

    // MARK: - The launch the arguments produce

    @Test
    func theAdvertisedArgsFormAValidLaunchInBothClientForms() throws {
        let standard: [String: Any] = ["auth": ["terminal": true] as [String: Any]]
        let earlier: [String: Any] = ["_meta": ["terminal-auth": true] as [String: Any]]
        for capabilities in [standard, earlier] {
            let args = try #require(terminalMethod(capabilities)?["args"] as? [String])

            // A standard client appends them to its base launch...
            try ZenCODESetupCommand.validateArguments(["zen", "--acp"] + args)
            try ZenCODESetupCommand.validateArguments(
                ["zen", "--acp", "--agent", "Developer", "--model", "provider:model",
                 "--working-directory", "/tmp", "--skills", "all"] + args
            )
            // ...an earlier one launches them in place of the default ones.
            try ZenCODESetupCommand.validateArguments(["zen"] + args)
            #expect(ZenCODESetupCommand.shouldRun(arguments: ["zen", "--acp"] + args))
            #expect(ZenCODESetupCommand.shouldRun(arguments: ["zen"] + args))
        }
    }
}
