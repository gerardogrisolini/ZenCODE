//
//  ZenConsentAndRequestsTests.swift
//  ZenApp
//
//  Consent decision mapping and content, and the answer-once bookkeeping of
//  the pending-request presentation: the window sheets and the menu popover.
//

import Foundation
import SwiftUI
import Synchronization
import Testing
import ZenCODECore

@testable import ZenAppControls

@Suite("ZenConsentSheet")
struct ZenConsentSheetTests {
    private func request(
        toolName: String = "local.exec",
        title: String = "Run a command",
        command: String,
        workingDirectory: String = "/Users/me/Projects/ZenCODE"
    ) -> AgentToolAuthorizationRequest {
        AgentToolAuthorizationRequest(
            turnID: nil,
            sessionID: "s",
            toolCallID: "c",
            toolName: toolName,
            title: title,
            kind: "execute",
            command: command,
            workingDirectory: workingDirectory
        )
    }

    @Test("buttons map to the terminal decisions")
    func decisionMapping() {
        #expect(ZenConsentChoice.allCases == [.allowOnce, .allowAlways, .deny])
        #expect(ZenConsentChoice.allowOnce.decision == .allowOnce)
        #expect(ZenConsentChoice.allowAlways.decision == .allowAlways)
        #expect(ZenConsentChoice.deny.decision == .denyOnce)
        #expect(ZenConsentChoice.allCases.map(\.title) == ["Allow once", "Always allow", "Deny"])
    }



    /// The runs of a consent command, as text and emphasis.
    private func runs(_ content: ZenConsentContent) -> [String] {
        (content.command?.runs ?? []).map { $0.isExecutable ? "*\($0.text)*" : $0.text }
    }




}

/// A clock the tests move by hand.
private final class ManualClock: Sendable {
    private let instant = Mutex(ContinuousClock.now)

    var now: ContinuousClock.Instant {
        instant.withLock { $0 }
    }

    func advance(by duration: Duration) {
        instant.withLock { $0 = $0.advanced(by: duration) }
    }
}

@Suite("ZenConsentGuard")
struct ZenConsentGuardTests {
    private func makeGuard(_ clock: ManualClock) -> ZenConsentGuard {
        ZenConsentGuard(now: { clock.now })
    }


    @Test("the sheet answers once")
    func answersOnce() {
        let clock = ManualClock()
        var consentGuard = makeGuard(clock)
        clock.advance(by: .seconds(1))
        let admitted5 = consentGuard.admit(.click)
        #expect(admitted5)
        let admitted6 = consentGuard.admit(.click)
        #expect(!admitted6)
        let admitted7 = consentGuard.admit(.key(isRepeat: false))
        #expect(!admitted7)
        let admitted8 = consentGuard.admit(.escape)
        #expect(!admitted8)
    }


    @Test("Esc denies at once, even during the grace period")
    func escapeDeniesAtOnce() {
        let clock = ManualClock()
        var consentGuard = makeGuard(clock)
        #expect(!consentGuard.isArmed)
        let admitted12 = consentGuard.admit(.escape)
        #expect(admitted12)
        #expect(ZenConsentChoice.escapeDecision == .denyOnce)
        clock.advance(by: .seconds(1))
        let admitted13 = consentGuard.admit(.key(isRepeat: false))
        #expect(!admitted13)
    }




}

@Suite("ZenConsentKeyAction")
struct ZenConsentKeyActionTests {
}

@Suite("ZenPendingRequests")
struct ZenPendingRequestsTests {







    private static let consent = AgentToolAuthorizationRequest(
        turnID: nil,
        sessionID: nil,
        toolCallID: "c",
        toolName: "local.exec",
        title: "",
        kind: "",
        command: "ls",
        workingDirectory: "/tmp"
    )

    private static let menuKinds: [ChatPendingRequest.Kind] = {
        let items = [ChatChoiceItem(id: "a", title: "A")]
        return [
            .chooseOne(title: "T", items: items, selectedID: nil),
            .chooseMany(title: "T", items: items, selectedIDs: []),
            .chooseManyWithFocus(title: "T", items: items, selectedIDs: [], focusedID: nil, toggleLabel: "x", confirmLabel: "y")
        ]
    }()



}
