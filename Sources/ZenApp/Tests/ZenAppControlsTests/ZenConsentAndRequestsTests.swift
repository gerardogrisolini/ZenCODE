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

    private static let directory = URL(filePath: "/tmp/start")
    private static let first = URL(filePath: "/tmp/start/a.png")
    private static let second = URL(filePath: "/tmp/start/b.mov")

    // MARK: - Attachment importer

    @Test("pickAttachment opens the importer with a single selection")
    func singleAttachmentPresentation() {
        let presentation = ZenPendingRequestPresentation(kind: .pickAttachment(startingAt: Self.directory))
        #expect(presentation == .attachmentPicker(startingAt: Self.directory, allowsMultipleSelection: false))
        #expect(presentation.automaticAnswer == nil)
    }

    @Test("pickAttachments opens the importer with a multiple selection")
    func multipleAttachmentPresentation() {
        let presentation = ZenPendingRequestPresentation(kind: .pickAttachments(startingAt: Self.directory))
        #expect(presentation == .attachmentPicker(startingAt: Self.directory, allowsMultipleSelection: true))
        #expect(presentation.automaticAnswer == nil)
    }

    @Test("a single selection answers the first file")
    func singleAttachmentAnswer() {
        let answer = ZenPendingRequestPresentation.attachmentAnswer(
            .success([Self.first, Self.second]),
            allowsMultipleSelection: false
        )
        #expect(answer == .attachment(Self.first))
    }

    @Test("a multiple selection answers every file, in order")
    func multipleAttachmentAnswer() {
        let answer = ZenPendingRequestPresentation.attachmentAnswer(
            .success([Self.first, Self.second]),
            allowsMultipleSelection: true
        )
        #expect(answer == .attachments([Self.first, Self.second]))
    }

    @Test("an empty selection or a failure answers nil, single or multiple")
    func attachmentAnswerWithoutFiles() {
        for allowsMultipleSelection in [false, true] {
            #expect(
                ZenPendingRequestPresentation.attachmentAnswer(
                    .success([]),
                    allowsMultipleSelection: allowsMultipleSelection
                ) == nil
            )
            #expect(
                ZenPendingRequestPresentation.attachmentAnswer(
                    .failure(CocoaError(.userCancelled)),
                    allowsMultipleSelection: allowsMultipleSelection
                ) == nil
            )
        }
    }

    @Test("the importer is not a sheet, for one file or several")
    func attachmentKindsHaveNoSheet() {
        let gate = ZenPendingRequestGate()
        #expect(ZenPresentedSheet(id: UUID(), kind: .pickAttachment(startingAt: Self.directory), gate: gate) == nil)
        #expect(ZenPresentedSheet(id: UUID(), kind: .pickAttachments(startingAt: Self.directory), gate: gate) == nil)
        // A kind with a sheet still gets one.
        #expect(ZenPresentedSheet(id: UUID(), kind: .toolConsent(Self.consent), gate: gate) != nil)
    }

    @Test("the menu kinds are menus and wait for the operator")
    func menuKindsWaitForTheOperator() {
        for kind in Self.menuKinds {
            let presentation = ZenPendingRequestPresentation(kind: kind)
            #expect(presentation.automaticAnswer == nil)
            if case .menu = presentation {} else {
                Issue.record("\(kind) should be presented as a menu")
            }
        }
    }
}
