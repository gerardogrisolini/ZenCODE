//
//  XcodeMCPTransportPolicyTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 25/12/26.
//
//  Which transport events mean that Xcode refused the MCP consent. Each one ends
//  the bridge, and Xcode asks the user again for the next.
//

import FeatureMCPBridgeKit
import Testing
import XcodeToolsFeature

@Suite
struct XcodeMCPTransportPolicyTests {
    private static func isConsentDenied(
        _ kind: LocalMCPTransportEvent.Kind,
        _ message: String = "",
        method: String? = nil,
        code: Int? = nil,
        pending: [String] = []
    ) -> Bool {
        let error = XcodeMCPTransportPolicy.make().errorClassifier(
            LocalMCPTransportEvent(
                kind: kind,
                message: message,
                requestMethod: method,
                errorCode: code,
                pendingRequestMethods: pending
            )
        )
        guard case .authorizationRequired? = error else {
            return false
        }
        return true
    }

    @Test(arguments: ["The build was cancelled.", "Permission denied", "The edit was rejected.", "Not allowed here"])
    func theErrorOfAToolIsNotARefusedConsent(message: String) {
        #expect(!Self.isConsentDenied(.serverError, message, method: "tools/call", code: -32603))
        #expect(Self.isConsentDenied(.serverError, message, method: "initialize", code: -32603))
        #expect(Self.isConsentDenied(.serverError, message, method: "tools/list", code: -32603))
    }

    @Test(arguments: ["initialize", "tools/list", "tools/call"])
    func aBridgeErrorOneIsARefusedConsentForEveryRequest(method: String) {
        #expect(Self.isConsentDenied(.serverError, "The operation failed.", method: method, code: 1))
        #expect(Self.isConsentDenied(
            .serverError, "IDEIntelligenceMessaging.BridgeError error 1.", method: method, code: -32603
        ))
        #expect(Self.isConsentDenied(.invalidMessage, "BridgeError Code=1", pending: [method]))
    }

    /// The raw output of the bridge also holds what the tools return.
    @Test
    func theOutputOfTheBridgeCountsOnlyWhileTheConnectionIsAuthorized() {
        for method in ["initialize", "tools/list"] {
            #expect(Self.isConsentDenied(.stdout, "BridgeError Code=1", pending: [method]))
            #expect(Self.isConsentDenied(.stderr, "Permission denied", pending: [method]))
        }
        for pending in [["tools/call"], []] {
            #expect(!Self.isConsentDenied(.stdout, "BridgeError Code=1", pending: pending))
            #expect(!Self.isConsentDenied(.stderr, "Permission denied", pending: pending))
        }
    }

    /// Without an error, a message no request waits for is a notification or the
    /// late answer to a cancelled request.
    @Test
    func anUnroutedMessageIsARefusedConsentOnlyWithAnError() {
        #expect(Self.isConsentDenied(.unroutedMessage, "Denied", code: -32603, pending: ["tools/list"]))
        #expect(!Self.isConsentDenied(.unroutedMessage, "Unrouted MCP response", pending: ["tools/list"]))
        #expect(!Self.isConsentDenied(.unroutedMessage, "Denied", code: -32603, pending: ["tools/call"]))
    }
}
