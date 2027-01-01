//
//  DirectToolExecutor+ConsentGate.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//
//  The consent gate every call but `local.exec` and `exec.job` passes before a
//  step can run it. The host knows no tool of a feature: it asks what the
//  feature that serves the call declares, and falls back to a generic request
//  whenever it cannot tell what the call would do.
//

import FeatureKit
import Foundation
import ToolCore
import ZenPackageMetadata

/// What the consent gate established about a call that may run.
///
/// The decision belongs to the feature it was read from: the steps after the
/// gate run the call with that feature, in the same revision of the catalog, or
/// not at all.
struct DirectToolHostGate: Sendable {
    /// The feature that serves the call and what it declares about the tool;
    /// `nil` when another step serves it.
    let declaration: SwiftFeatureToolDeclaration?
    /// What the feature answered about this call; `nil` when it was not asked.
    let preflight: FeatureToolPreflight?
    /// The name of the tool when the gate processed a call of a feature, sent to
    /// the feature with the invocation (`FeatureContext.hostGatedToolName`): the
    /// call needed no consent, or the user gave it, or this host has nobody to
    /// ask.
    let hostGatedToolName: String?

    init(
        declaration: SwiftFeatureToolDeclaration? = nil,
        preflight: FeatureToolPreflight? = nil,
        hostGatedToolName: String? = nil
    ) {
        self.declaration = declaration
        self.preflight = preflight
        self.hostGatedToolName = hostGatedToolName
    }
}

extension DirectToolExecutor {
    /// Asks the user for the consent `toolCall` needs, if any, and throws when it
    /// is not given or the feature refuses the call. In order:
    ///
    /// 1. A local tool that changes files asks when a path is outside the
    ///    workspace, whoever serves the name, and is refused when a path is one no
    ///    local tool may touch. For a call whose grant names the scaffold of a
    ///    feature (`mayScaffoldFeatures`), the features directory is part of the
    ///    workspace: it is where that work is done.
    /// 2. A tool of a feature that requires a preflight asks what the preflight
    ///    says, and nothing when it says nothing. A preflight that fails stops the
    ///    call.
    /// 3. Any other tool whose name needs consent
    ///    (``SwiftFeatureRuntime/consentRequiredToolNames``) asks for every call,
    ///    whoever serves it: a feature, an MCP server, or a provider. So does a
    ///    name the host cannot match to a tool of its feature
    ///    (``SwiftFeatureToolDeclaration/isUncertain``).
    ///
    /// Without an authorization handler nothing is asked and the call goes on, but
    /// the preflight runs all the same: a feature can refuse the call, and what it
    /// says about live frames is in the result.
    ///
    /// Before any of that, under a read-only grant (`readOnlyGrant`), a tool of a
    /// feature that the grant does not admit is refused as one not granted.
    func passConsentGate(
        sessionID: String?,
        toolCall: DirectAgentToolCall,
        workingDirectory: URL,
        directlyAllowed: Bool,
        featureAllowed: Bool,
        readOnlyGrant: Bool,
        mayScaffoldFeatures: Bool = false
    ) async throws -> DirectToolHostGate {
        let servedByFeature = featureAllowed
            && !(directlyAllowed && runsBeforeFeatures(toolCall.name, sessionID: sessionID))
        let (declaration, nameNeedsConsent) = await swiftFeatureRuntime.gateFacts(
            forToolNamed: toolCall.name,
            servedByFeature: servedByFeature
        )
        if readOnlyGrant, declaration?.isAdmittedByReadOnlyGrant == false {
            throw DirectToolExecutorError.toolNotAllowed(toolCall.name)
        }
        try refuseScreenShareStartIfNeeded(sessionID: sessionID, toolCall: toolCall, declaration: declaration)
        var preflight: FeatureToolPreflight?
        if let declaration, declaration.requiresPreflight {
            preflight = try await swiftFeatureRuntime.preflight(
                toolCall: toolCall,
                workingDirectory: workingDirectory,
                from: declaration
            )
        }
        // A preflight with nothing to authorize exempts only a tool the feature is
        // known to list.
        let needsGenericConsent = preflight?.authorization == nil
            && (declaration?.isUncertain == true || (preflight == nil && nameNeedsConsent))

        if let authorizationHandler {
            let identity = delegatedAuthorizationIdentity
            var request = try Self.fileMutationAuthorizationRequest(
                sessionID: sessionID,
                toolCall: toolCall,
                workingDirectory: workingDirectory,
                additionalWorkspaceRoots: SessionWorkspaceRoots.additionalDirectories(forSessionID: sessionID)
                    + (mayScaffoldFeatures ? [SwiftFeatureRegistry.appFeatureRootURL()] : []),
                delegatedIdentity: identity
            )
            if request == nil, let authorization = preflight?.authorization {
                request = Self.authorizationRequest(
                    for: authorization,
                    sessionID: sessionID,
                    toolCall: toolCall,
                    workingDirectory: workingDirectory,
                    delegatedIdentity: identity
                )
            } else if request == nil, needsGenericConsent {
                request = Self.genericAuthorizationRequest(
                    sessionID: sessionID,
                    toolCall: toolCall,
                    workingDirectory: workingDirectory,
                    note: declaration.flatMap { Self.genericRequestNote(for: $0, preflight: preflight) },
                    delegatedIdentity: identity
                )
            }
            if let request, await !authorizationHandler(request) {
                throw Self.authorizationDenial(of: toolCall, command: request.command)
            }
        }
        return DirectToolHostGate(
            declaration: declaration,
            preflight: preflight,
            hostGatedToolName: declaration != nil && (preflight != nil || needsGenericConsent)
                ? toolCall.name
                : nil
        )
    }

    /// Asks the user for a `sessions.*` call that sends to another session under
    /// a read-only grant, with the generic request, and throws unless it is
    /// approved. Unlike the gate, it refuses the call when there is nobody to
    /// ask.
    func requireSessionToolConsent(
        sessionID: String?,
        toolCall: DirectAgentToolCall,
        workingDirectory: URL
    ) async throws {
        let request = Self.genericAuthorizationRequest(
            sessionID: sessionID,
            toolCall: toolCall,
            workingDirectory: workingDirectory
        )
        guard await authorizationHandler?(request) == true else {
            throw Self.authorizationDenial(of: toolCall, command: request.command)
        }
    }

    /// The error of a call whose consent request, for `command`, was not
    /// approved.
    private static func authorizationDenial(
        of toolCall: DirectAgentToolCall,
        command: String
    ) -> DirectToolExecutorError {
        .authorizationDenied("""
        Operation cancelled.
        The user did not approve this `\(toolCall.name)` request, so no changes were made.

        Requested operation:
        \(command)
        """)
    }

    /// Whether a step that precedes the features runs `toolName`: a core tool or
    /// a provider of the session. What a feature declares about the same name
    /// then says nothing about the call.
    private func runsBeforeFeatures(_ toolName: String, sessionID: String?) -> Bool {
        Self.isCoreLocalFileOrTextToolName(toolName)
            || toolProviderRegistry(forSessionID: sessionID).executor(for: toolName) != nil
    }

    /// What a generic request tells the user about the feature that serves the
    /// call: that its tools could not be read, or, when they were and the tool
    /// declares nothing, that `zen --setup` has a version of the feature that
    /// describes its own operations. Only a feature of the catalog has one.
    private static func genericRequestNote(
        for declaration: SwiftFeatureToolDeclaration,
        preflight: FeatureToolPreflight?
    ) -> String? {
        guard declaration.isListingComplete else {
            return "the tools of this feature could not be read: try again later, or check that the feature works"
        }
        guard preflight == nil, declaration.contract == nil,
              SwiftBundledFeatureCatalog.entries.contains(where: { $0.metadata.id == declaration.feature.id })
        else {
            return nil
        }
        return "update this feature with zen --setup for a clearer request"
    }

    /// The request for what a feature says the call does. A shell command follows
    /// the policy of `local.exec`, with its analysis, cache keys, and persisted
    /// approvals: `nil` when that policy finds it safe.
    static func authorizationRequest(
        for authorization: FeatureToolAuthorization,
        sessionID: String?,
        toolCall: DirectAgentToolCall,
        workingDirectory: URL,
        delegatedIdentity: AgentToolAuthorizationRequest.DelegatedIdentity? = nil
    ) -> AgentToolAuthorizationRequest? {
        switch authorization {
        case let .operation(title, command, destructive):
            AgentToolAuthorizationRequest(
                sessionID: sessionID,
                toolCallID: toolCall.id,
                toolName: toolCall.name,
                title: title,
                kind: destructive ? "destructive" : "other",
                command: command,
                workingDirectory: workingDirectory.path,
                delegatedIdentity: delegatedIdentity
            )
        case let .shellCommand(command):
            localExecAuthorizationRequest(
                sessionID: sessionID,
                toolCallID: toolCall.id,
                command: command,
                cwd: workingDirectory,
                delegatedIdentity: delegatedIdentity
            )
        }
    }

    /// The request for a call the host can only describe by its name and its
    /// arguments, whole, as the tool receives them: the user approves nothing the
    /// request does not show, and an "always" decision, remembered by the command,
    /// covers these arguments only. `note` follows them as a comment.
    static func genericAuthorizationRequest(
        sessionID: String?,
        toolCall: DirectAgentToolCall,
        workingDirectory: URL,
        note: String? = nil,
        delegatedIdentity: AgentToolAuthorizationRequest.DelegatedIdentity? = nil
    ) -> AgentToolAuthorizationRequest {
        AgentToolAuthorizationRequest(
            sessionID: sessionID,
            toolCallID: toolCall.id,
            toolName: toolCall.name,
            title: "Run \(toolCall.name)",
            kind: "destructive",
            command: "\(toolCall.name) \(toolCall.argumentsJSON)" + (note.map { " # \($0)" } ?? ""),
            workingDirectory: workingDirectory.path,
            delegatedIdentity: delegatedIdentity
        )
    }
}
