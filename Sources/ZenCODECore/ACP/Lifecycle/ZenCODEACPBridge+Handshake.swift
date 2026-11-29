//
//  ZenCODEACPBridge+Handshake.swift
//  ZenCODE
//
//  The ACP connection handshake: initialize, authenticate with the methods it
//  advertises, and the _zencode/model/preload warm-up.
//

import Foundation
import ToolCore
import ZenCODERuntime

extension ZenCODEACPBridge {
    public func initialize(id: JSONValue?, params: [String: Any]) async throws {
        try ensureNotShutDown()
        clientFileSystem = ACPClientFileSystem.negotiated(writer: writer, params: params)
        // A client that draws its own tool-call rows names itself here (Xcode
        // does): its calls are presented so that they carry the tool and its
        // target where the client shows them (see `ACPToolCallChrome`).
        toolCallChrome = ACPToolCallChrome.advertised(in: params)
        let capabilities = params["clientCapabilities"] as? [String: Any]
        let elicitation = capabilities?["elicitation"] as? [String: Any]
        clientSupportsFormElicitation = elicitation?["form"] as? [String: Any] != nil
        let protocolVersion = 1
        let authMethods = Self.authenticationMethods(from: params)
        advertisedAuthenticationMethodIDs = Set(
            authMethods.compactMap { $0["id"] as? String }
        )
        let defaultModelID = defaultSessionModelID()
        let result: [String: Any] = [
            "protocolVersion": protocolVersion,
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
                    "close": [:],
                    "delete": [:],
                    "list": [:],
                    "resume": [:]
                ]
            ],
            "agentInfo": [
                "name": "ZenCODE",
                "title": "ZenCODE",
                "version": agentVersion
            ],
            "authMethods": authMethods,
            "_meta": [
                "models": modelState(for: defaultModelID)
            ]
        ]
        await writer.sendResultIfRequest(id: id, result: JSONValue.acpValue(from: result))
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
            result: JSONValue.acpValue(from: ["modelID": modelID])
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
