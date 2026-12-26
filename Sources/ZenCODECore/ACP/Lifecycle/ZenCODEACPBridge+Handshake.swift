//
//  ZenCODEACPBridge+Handshake.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The ACP connection handshake: initialize, which selects the version of the
//  connection, the ACP v1 answer, authenticate with the methods it advertises,
//  and the _zencode/model/preload warm-up. The ACP v2 answer is in
//  `ZenCODEACPBridge+HandshakeV2.swift`.
//

import Foundation
import ToolCore
import ZenCODERuntime

extension ZenCODEACPBridge {
    /// Selects the highest version the bridge speaks that is not above the
    /// requested one, and answers in the shape of that version. A request that
    /// fails leaves the connection as it was.
    ///
    /// An ACP v1 client may repeat `initialize` at any time. ACP v2 admits it
    /// only before the first other request, so a connection never enters or
    /// leaves v2 once it served one: a v1 connection that did answers any later
    /// version with v1, the only one it still speaks.
    public func initialize(id: JSONValue?, params: [String: Any]) async throws {
        try ensureNotShutDown()
        guard protocolVersion == .v1 || !didReceiveOtherRequest else {
            throw ACPError.invalidRequest(Self.lateInitializeMessage)
        }
        let requested = try requestedProtocolVersion(from: params)
        guard let version = ACPProtocolVersion.negotiated(requested: requested) else {
            throw ACPError.unsupportedProtocolVersion(requested: requested)
        }
        if version == .v1 || didReceiveOtherRequest {
            await initializeV1(id: id, params: params)
        } else {
            try await initializeV2(id: id, params: params, requested: requested)
        }
    }

    private static let lateInitializeMessage = "initialize must come before every other request."

    /// The `protocolVersion` of an `initialize`, read before any other
    /// parameter. A client that sends none speaks v1, unless the connection
    /// already selected v2, where the field is required.
    private func requestedProtocolVersion(from params: [String: Any]) throws -> Int {
        guard let value = params["protocolVersion"] else {
            guard protocolVersion == .v1 else {
                throw ACPError.invalidParams("initialize requires params.protocolVersion.")
            }
            return ACPProtocolVersion.v1.rawValue
        }
        guard let number = JSONValue(jsonObject: value).numberValue,
              let requested = Int(exactly: number),
              ACPProtocolVersion.validRequests.contains(requested) else {
            throw ACPError.invalidParams("protocolVersion must be an integer from 0 to 65535.")
        }
        return requested
    }

    private func initializeV1(id: JSONValue?, params: [String: Any]) async {
        let previous = (version: protocolVersion, exposesChildSessions: exposesChildSessions)
        protocolVersion = .v1
        clientFileSystem = ACPClientFileSystem.negotiated(writer: writer, params: params)
        let capabilities = params["clientCapabilities"] as? [String: Any]
        let elicitation = capabilities?["elicitation"] as? [String: Any]
        clientSupportsFormElicitation = elicitation?["form"] as? [String: Any] != nil
        let clientSession = capabilities?["session"] as? [String: Any]
        clientReadsNotices = clientSession?["notices"] is [String: Any]
        clientReadsCompactions = clientSession?["compaction"] is [String: Any]
        // The agents of an open session are told of in one way as long as it
        // lives: a repeated `initialize` changes it only while none is open.
        if sessions.isEmpty {
            exposesChildSessions = capabilities?["subagents"] is [String: Any]
        }
        let authMethods = Self.authenticationMethods(from: params)
        advertisedAuthenticationMethodIDs = Set(
            authMethods.compactMap { $0["id"] as? String }
        )
        let defaultModelID = defaultSessionModelID()
        let result: [String: Any] = [
            "protocolVersion": ACPProtocolVersion.v1.rawValue,
            "agentCapabilities": [
                "loadSession": true,
                "promptCapabilities": [
                    "image": true,
                    "audio": false,
                    "embeddedContext": true
                ],
                "mcpCapabilities": [
                    "http": true,
                    "sse": false
                ],
                "sessionCapabilities": [
                    "additionalDirectories": [:],
                    "close": [:],
                    "delete": [:],
                    "list": [:],
                    "resume": [:],
                    "systemPrompt": [:],
                    "title": [:],
                    "options": [:]
                ]
            ],
            "agentInfo": Self.implementationInfo,
            "authMethods": authMethods,
            "_meta": [
                "models": modelState(for: defaultModelID)
            ]
        ]
        if previous != (.v1, exposesChildSessions) {
            await writer.use(.v1, exposesChildSessions: exposesChildSessions)
            // Before a session can create an agent, as on ACP v2.
            await followSubAgentStreams()
        }
        await writer.sendResultIfRequest(id: id, result: JSONValue(jsonObject: result))
    }

    /// What ZenCODE tells the client about itself.
    static var implementationInfo: [String: Any] {
        [
            "name": "ZenCODE",
            "title": "ZenCODE",
            "version": agentVersion
        ]
    }

    public func authenticate(id: JSONValue?, params: [String: Any]) async throws {
        try ensureNotShutDown()

        guard let methodID = params["methodId"] as? String else {
            throw ACPError.invalidParams("Missing or invalid methodId.")
        }
        guard advertisedAuthenticationMethodIDs.contains(methodID) else {
            throw ACPError.invalidParams("Authentication method was not advertised: \(methodID)")
        }

        await writer.sendResultIfRequest(id: id, result: .object([:]))
    }

    /// Authentication methods advertised by `initialize`, depending on what the
    /// client declares in `clientCapabilities`.
    ///
    /// - `zencode-client-compatibility` (`type: agent`): offered to clients that
    ///   declare an `auth` capability. Some ACP clients require an
    ///   authentication-method acknowledgement before starting a session even
    ///   when provider authentication is managed by the agent itself, so this
    ///   method is a no-op acknowledgement.
    /// - `zencode-setup` (`type: terminal`): offered to clients that declare
    ///   terminal authentication (see ``clientSupportsTerminalAuthentication(_:)``:
    ///   the standard `clientCapabilities.auth.terminal: true`, or, for earlier
    ///   clients, the `_meta.terminal-auth: true` extension). The client
    ///   launches an interactive process with `args` and waits for its exit
    ///   status, then reconnects and initializes the agent again. The standard
    ///   client appends `args` to the base launch of the ACP connection, so the
    ///   process is `zen --acp [base options] --setup`; an earlier client
    ///   launches `args` in place of the default ones, `zen --setup`. Both
    ///   forms open the interactive setup (provider and sign-in) and exit when
    ///   it ends, with status 0 when ZenCODE is configured
    ///   (see ``ZenCODESetupCommand``).
    ///
    /// The agent method, when present, always comes first. A client declaring
    /// neither capability receives no authentication method.
    static func authenticationMethods(from params: [String: Any]) -> [[String: Any]] {
        let clientCapabilities = params["clientCapabilities"] as? [String: Any]
        var methods: [[String: Any]] = []

        if clientCapabilities?["auth"] != nil {
            methods.append([
                "id": "zencode-client-compatibility",
                "name": "Continue with ZenCODE",
                "description": "Continue to the ZenCODE session.",
                "type": "agent"
            ])
        }

        if clientSupportsTerminalAuthentication(clientCapabilities) {
            methods.append([
                "id": "zencode-setup",
                "name": "Set up ZenCODE",
                "type": "terminal",
                "args": [ZenCODESetupCommand.option]
            ])
        }

        return methods
    }

    /// Whether the client can run a `terminal` authentication method.
    ///
    /// The standard field `clientCapabilities.auth.terminal` takes precedence:
    /// when it is present and not `null`, it alone decides (only the boolean
    /// `true` enables the method), whatever the extension says, so a client
    /// declaring `auth.terminal: false` is never offered the method by a
    /// leftover `_meta.terminal-auth: true`. Only when the standard field is
    /// absent (or `null`, or `auth` is not an object) does the earlier
    /// extension `clientCapabilities._meta.terminal-auth: true` apply, which
    /// keeps clients that predate the standard field working. Declaring both
    /// never yields two methods.
    static func clientSupportsTerminalAuthentication(
        _ clientCapabilities: [String: Any]?
    ) -> Bool {
        if let standard = (clientCapabilities?["auth"] as? [String: Any])?["terminal"],
           !(standard is NSNull) {
            return standard as? Bool == true
        }
        let clientMeta = clientCapabilities?["_meta"] as? [String: Any]
        return clientMeta?["terminal-auth"] as? Bool == true
    }

    public func preloadModel(id: JSONValue?, params: [String: Any]) async throws {
        try ensureConfigured()
        // `preloadModel` builds a runtime backend, so it is fenced like the
        // session-creating handlers.
        let operation = try registerLifecycleOperation()
        defer { finishLifecycleOperation(operation) }

        let preloadConfiguration = defaultSessionConfiguration(sessionID: "preload")
            .withModelID(Self.modelID(from: params) ?? configuration.effectiveModelID)
        let modelID = try await sessionRunner.preloadModel(
            configuration: preloadConfiguration
        ) { _ in }
        try ensureLifecycleOperationLive(operation)
        await writer.sendResultIfRequest(
            id: id,
            result: JSONValue(jsonObject: ["modelID": modelID])
        )
    }

    private func defaultSessionConfiguration(
        sessionID: String
    ) -> AgentCoreSessionConfiguration {
        AgentCoreSessionConfiguration(
            sessionID: sessionID,
            modelID: configuration.effectiveModelID,
            agentID: configuration.selectedAgent?.id,
            agentName: configuration.selectedAgent?.name,
            agentRole: configuration.selectedAgent?.role,
            workingDirectory: configuration.workingDirectory,
            systemPrompt: nil,
            cacheKey: nil,
            history: [],
            maxToolRounds: configuration.maxToolRounds,
            maxOutputTokens: configuration.maxOutputTokens,
            appMode: configuration.appMode,
            thinkingSelection: nil,
            preserveThinking: false
        )
    }
}
