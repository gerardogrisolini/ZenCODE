//
//  ZenFileArtifactCardTests.swift
//  ZenAppTranscriptTests
//
//  What an artifact card decides apart from its views: the text it shows in
//  place of a diff it does not have (the terminal's), the accessibility value
//  of an unread card, and when opening a card tells its owner.
//

import AppKit
import Foundation
import SwiftUI
import Testing
import ToolCore

@testable import ZenAppTranscript

@Suite("File artifact card")
@MainActor
struct ZenFileArtifactCardTests {
    private static let modified = FileChangeArtifact(
        absolutePath: "/p/a.swift", displayPath: "a.swift", status: .modified,
        additions: 1, deletions: 1, oldText: "x\n", newText: "y\n"
    )
    /// No old or new text, no patch, no explanation: nothing to show.
    private static let withoutEvidence = FileChangeArtifact(
        absolutePath: "/p/b.swift", displayPath: "b.swift", status: .modified,
        hasLineCounts: false
    )
    private static let binary = FileChangeArtifact(
        absolutePath: "/p/logo.png", displayPath: "logo.png", status: .added,
        hasLineCounts: false, isBinary: true
    )

    private func height(of view: some View, scheme: ColorScheme) -> CGFloat {
        let host = NSHostingView(rootView: view
            .environment(\.colorScheme, scheme)
            .frame(width: 420))
        host.layoutSubtreeIfNeeded()
        return host.fittingSize.height
    }

    @Test("A file without a diff says so, in the terminal's words; a binary file says it is binary")
    func messagesFollowTheTerminal() {
        #expect(ZenFileArtifactPresentation.noDiffMessage == "No diff to show for this file.")
        #expect(ZenFileArtifactPresentation.binaryMessage == "Binary file: no diff to show.")
        #expect(ZenFileArtifactPresentation.diffUnavailableMessage(for: Self.withoutEvidence)
            == "No diff to show for this file.")
        #expect(ZenFileArtifactPresentation.diffUnavailableMessage(for: Self.binary)
            == "Binary file: no diff to show.")
    }

    @Test("The detail of a file without a diff, or of a binary one, shows its message")
    func detailShowsTheMessage() {
        for scheme in [ColorScheme.light, .dark] {
            // An artifact with evidence has a diff; one without has the message.
            #expect(height(of: ZenFileArtifactDetails(artifact: Self.modified, explanation: nil), scheme: scheme) > 0)
            #expect(height(of: ZenFileArtifactDetails(artifact: Self.withoutEvidence, explanation: nil), scheme: scheme) > 0)
            #expect(height(of: ZenFileArtifactDetails(artifact: Self.binary, explanation: nil), scheme: scheme) > 0)
            // The explanation, when there is one, goes before the message.
            let alone = height(of: ZenFileArtifactDetails(artifact: Self.withoutEvidence, explanation: nil), scheme: scheme)
            let explained = height(
                of: ZenFileArtifactDetails(artifact: Self.withoutEvidence, explanation: "Touched."),
                scheme: scheme
            )
            #expect(explained > alone)
        }
    }

    @Test("An unread card is `Unread` for accessibility; a read one says nothing")
    func accessibilityValue() {
        #expect(ZenFileArtifactPresentation.accessibilityValue(readed: false) == "Unread")
        #expect(ZenFileArtifactPresentation.accessibilityValue(readed: true).isEmpty)
    }

    @Test("Opening a card tells its owner each time it opens, and closing never does")
    func onlyOpeningTellsTheOwner() {
        var opened = 0
        var isExpanded = false

        ZenFileArtifactPresentation.toggle(&isExpanded, onOpen: { opened += 1 })
        #expect(isExpanded)
        #expect(opened == 1)

        ZenFileArtifactPresentation.toggle(&isExpanded, onOpen: { opened += 1 })
        #expect(!isExpanded)
        #expect(opened == 1)

        ZenFileArtifactPresentation.toggle(&isExpanded, onOpen: { opened += 1 })
        #expect(isExpanded)
        #expect(opened == 2)

        // Without an owner it only toggles.
        ZenFileArtifactPresentation.toggle(&isExpanded, onOpen: nil)
        #expect(!isExpanded)
        ZenFileArtifactPresentation.toggle(&isExpanded, onOpen: nil)
        #expect(isExpanded)
        #expect(opened == 2)
    }

    @Test("The card lays out unread and read, with and without a diff, in light and dark", arguments: [ColorScheme.light, .dark])
    func cardLaysOut(scheme: ColorScheme) {
        for artifact in [Self.modified, Self.withoutEvidence, Self.binary] {
            for readed in [false, true] {
                let card = ZenFileArtifactCard(artifact: artifact, agentID: "agent_1", readed: readed, onOpen: {})
                #expect(height(of: card, scheme: scheme) > 0)
            }
        }
        // The default is a card that tracks nothing: it does not show unread,
        // so its size does not depend on the dot.
        let plain = height(of: ZenFileArtifactCard(artifact: Self.modified, agentID: nil), scheme: scheme)
        let read = height(of: ZenFileArtifactCard(artifact: Self.modified, agentID: nil, readed: true), scheme: scheme)
        let unread = height(of: ZenFileArtifactCard(artifact: Self.modified, agentID: nil, readed: false), scheme: scheme)
        #expect(plain == read)
        #expect(unread == read)
    }
}
