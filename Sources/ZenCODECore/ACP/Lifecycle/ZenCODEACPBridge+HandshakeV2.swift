//
//  ZenCODEACPBridge+HandshakeV2.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//
//  The ACP v2 side of the connection handshake: the answer of initialize, and
//  auth/login and auth/logout for the method it advertises.
//

import Foundation
import ToolCore
import ZenCODERuntime

extension ZenCODEACPBridge {
    /// Answers an `initialize` that selected ACP v2.
    ///
    /// `requested` is the version the client asked for. One newer than v2 was
    /// written for a version the bridge does not know, so what cannot be read
    /// of it is ignored instead of refused. A capability that cannot be read is
    /// always one the client does not have.
    ///
    /// ACP v2 has no client file system, so the connection has none.
    func initializeV2(id: JSONValue?, params: [String: Any], requested: Int) async throws {
        // The answer is what initializes the connection: a notification has
        // none, and does nothing.
        guard let id else {
            return
        }
        // The first `initialize` arrives through the v1 dispatch, which admits
        // any id.
        guard Self.isV2RequestID(id) else {
            await writer.sendError(id: .null, code: -32600, message: Self.invalidRequestIDMessage)
            return
        }
        if requested == ACPProtocolVersion.v2.rawValue {
            let info = params["info"] as? [String: Any]
            guard info?["name"] is String, info?["version"] is String else {
                throw ACPError.invalidParams("initialize requires params.info with a name and a version.")
            }
        }

        let capabilities = params["capabilities"] as? [String: Any]
        let elicitation = capabilities?["elicitation"] as? [String: Any]
        let authMethods = Self.authenticationMethodsV2(clientCapabilities: capabilities)
        protocolVersion = .v2
        exposesChildSessions = true
        clientFileSystem = nil
        clientSupportsFormElicitation = elicitation?["form"] is [String: Any]
        clientReadsNotices = true
        clientReadsCompactions = true
        advertisedAuthenticationMethodIDs = Set(
            authMethods.compactMap { $0["methodId"] as? String }
        )
        let result: [String: Any] = [
            "protocolVersion": ACPProtocolVersion.v2.rawValue,
            "capabilities": [
                "session": [
                    "prompt": [
                        "image": [:],
                        "embeddedContext": [:]
                    ],
                    "mcp": [
                        "stdio": [:],
                        "http": [:]
                    ],
                    "delete": [:],
                    "additionalDirectories": [:],
                    "systemPrompt": [:],
                    "title": [:],
                    "options": [:]
                ]
            ],
            "info": Self.implementationInfo,
            "authMethods": authMethods,
            "_meta": [
                "models": modelState(for: defaultSessionModelID())
            ]
        ]
        await writer.use(.v2)
        // Before a session can create an agent: one is followed from its next
        // turn on only.
        await followSubAgentStreams()
        await writer.sendResultIfRequest(id: id, result: JSONValue(jsonObject: result))
    }

    /// The authentication methods of a v2 connection: the terminal setup alone,
    /// for a client that declares `capabilities.auth.terminal` as an object. It
    /// is the method v1 describes in ``authenticationMethods(from:)``. The
    /// `agent` method v1 offers for compatibility has nothing to do in v2.
    static func authenticationMethodsV2(clientCapabilities: [String: Any]?) -> [[String: Any]] {
        let auth = clientCapabilities?["auth"] as? [String: Any]
        guard auth?["terminal"] is [String: Any] else {
            return []
        }
        return [[
            "methodId": "zencode-setup",
            "name": "Set up ZenCODE",
            "type": "terminal",
            "args": [ZenCODESetupCommand.option]
        ]]
    }

    /// `auth/login`: a `terminal` method never goes through it, and the bridge
    /// advertises no other, so every `methodId` is refused.
    func loginV2(params: [String: Any]) throws {
        try ensureAuthenticationAdvertised(method: "auth/login")
        guard let methodID = params["methodId"] as? String else {
            throw ACPError.invalidParams("Missing or invalid methodId.")
        }
        guard advertisedAuthenticationMethodIDs.contains(methodID) else {
            throw ACPError.invalidParams("Authentication method was not advertised: \(methodID)")
        }
        throw ACPError.invalidParams(
            "Authentication method runs in a terminal, not with auth/login: \(methodID)"
        )
    }

    /// `auth/logout`: from here on this connection answers `auth_required`
    /// where authentication is needed (``ensureConfigured()``), until the
    /// client connects again. The credentials stay: the terminal and the other
    /// channels use the same ones. Logging out twice is the same.
    func logoutV2(id: JSONValue?) async throws {
        try ensureAuthenticationAdvertised(method: "auth/logout")
        didLogOut = true
        await writer.sendResultIfRequest(id: id, result: .object([:]))
    }

    static let loggedOutMessage =
        "Authentication required: this connection logged out. "
        + "Use the \"Set up ZenCODE\" terminal authentication method, then connect again."

    /// A connection that was offered no method has neither `auth/login` nor
    /// `auth/logout`.
    private func ensureAuthenticationAdvertised(method: String) throws {
        try ensureNotShutDown()
        guard !advertisedAuthenticationMethodIDs.isEmpty else {
            throw ACPError.methodNotFound(method)
        }
    }
}
