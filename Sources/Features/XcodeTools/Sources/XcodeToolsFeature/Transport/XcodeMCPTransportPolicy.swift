//
//  XcodeMCPTransportPolicy.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
public import FeatureMCPBridgeKit

/// Supplies the mcpbridge-specific exception handling without making the MCP
/// transport itself aware of Xcode, its consent UI, or Unified Logging.
public nonisolated enum XcodeMCPTransportPolicy {
    public static func make() -> LocalMCPTransportPolicy {
        LocalMCPTransportPolicy(
            handshake: .optimisticInitialized,
            diagnosticMonitor: { processID in
                #if os(macOS)
                LocalMCPDiagnosticMonitorConfiguration(
                    executablePath: "/usr/bin/log",
                    arguments: [
                        "stream",
                        "--style", "compact",
                        "--predicate", "processID == \(processID)",
                        "--info",
                        "--debug"
                    ]
                )
                #else
                _ = processID
                return nil
                #endif
            },
            errorClassifier: authorizationError(for:)
        )
    }

    /// A classified event ends the bridge, and Xcode asks the user again for every
    /// new one. So the words of a refusal count only while the connection is being
    /// authorized: during a tool call they are the tool's own output or error.
    private static func authorizationError(
        for event: LocalMCPTransportEvent
    ) -> MCPClientError? {
        switch event.kind {
        case .stderr:
            return isAwaitingAuthorization(event)
                && messageLooksLikeConsentDenied(event.message)
                ? XcodeMCPServerConfiguration.authorizationError()
                : nil

        case .stdout:
            return isAwaitingAuthorization(event)
                && bridgeOutputLooksLikeConsentDenied(event.message)
                ? XcodeMCPServerConfiguration.authorizationError()
                : nil

        case .invalidMessage:
            return hasPendingToolsList(event)
                || bridgeOutputLooksLikeConsentDenied(event.message)
                ? XcodeMCPServerConfiguration.authorizationError()
                : nil

        case .serverError:
            guard event.requestMethod == "tools/list"
                || ["initialize", "tools/call"].contains(event.requestMethod) else {
                return nil
            }
            if event.requestMethod == "tools/list"
                || (event.requestMethod == "initialize"
                    && messageLooksLikeConsentDenied(event.message))
                || bridgeErrorLooksLikeConsentDenied(
                    message: event.message,
                    code: event.errorCode
                ) {
                return XcodeMCPServerConfiguration.authorizationError()
            }
            return nil

        case .missingResult:
            return event.requestMethod == "tools/list"
                ? XcodeMCPServerConfiguration.authorizationError()
                : nil

        case .unroutedMessage:
            // Without an error it is a notification, or the late answer to a
            // request that was cancelled.
            return hasPendingToolsList(event) && event.errorCode != nil
                ? XcodeMCPServerConfiguration.authorizationError()
                : nil

        case .stdoutClosed, .processExited:
            if messageLooksLikeConsentDenied(event.message) || !event.hasStderrOutput {
                return XcodeMCPServerConfiguration.authorizationError()
            }
            return nil

        case .diagnostic:
            guard hasPendingToolsList(event) else {
                return nil
            }
            let lowered = event.message.lowercased()
            return lowered.contains("listtools request failed")
                || lowered.contains("bridgeerror code=1")
                || (lowered.contains("bridgeerror") && lowered.contains("code=1"))
                ? XcodeMCPServerConfiguration.authorizationError()
                : nil

        @unknown default:
            return nil
        }
    }

    /// Xcode asks for the consent while one of these requests is pending.
    private static func isAwaitingAuthorization(_ event: LocalMCPTransportEvent) -> Bool {
        hasPendingToolsList(event) || event.pendingRequestMethods.contains("initialize")
    }

    private static func hasPendingToolsList(_ event: LocalMCPTransportEvent) -> Bool {
        event.pendingRequestMethods.contains("tools/list")
    }

    private static func messageLooksLikeConsentDenied(_ message: String) -> Bool {
        let lowered = message.lowercased()
        return lowered.contains("permission")
            || lowered.contains("authorize")
            || lowered.contains("authorization")
            || lowered.contains("authorisation")
            || lowered.contains("consent")
            || lowered.contains("denied")
            || lowered.contains("not allowed")
            || lowered.contains("not permitted")
            || lowered.contains("rejected")
            || lowered.contains("declined")
            || lowered.contains("cancelled")
            || lowered.contains("canceled")
    }

    private static func bridgeOutputLooksLikeConsentDenied(_ message: String) -> Bool {
        let lowered = message.lowercased()
        return lowered.contains("bridgeerror code=1")
            || lowered.contains("bridgeerror code 1")
            || lowered.contains("bridgeerror 1")
            || (lowered.contains("ideintelligencemessaging")
                && lowered.contains("bridgeerror")
                && lowered.contains("code=1"))
    }

    private static func bridgeErrorLooksLikeConsentDenied(
        message: String,
        code: Int?
    ) -> Bool {
        let lowered = message.lowercased()
        return code == 1
            || lowered.contains("bridgeerror code=1")
            || lowered.contains("bridgeerror error 1")
            || lowered.contains("bridgeerror code 1")
            || lowered.contains("bridgeerror 1")
    }
}
