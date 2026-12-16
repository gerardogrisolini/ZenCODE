//
//  StatusPresentation.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 15/12/26.
//
//  The channel-neutral vocabulary of the status overviews (task graph and
//  sub-agents): the color role of a status and the fragments of a summary
//  line. Each front end gives them its own colors.
//

/// The color role of a status in an overview. The terminal maps it onto
/// `TerminalStyle.Status`, the macOS app onto its palette's status colors.
public enum StatusRole: Sendable, Equatable, CaseIterable {
    case queued
    case active
    case success
    case failure
    case inactive
}

/// One fragment of an overview's summary line, such as `✓ 3 completed`.
public struct StatusSummarySegment: Sendable, Equatable {
    public let text: String
    /// The color role, or `nil` for the neutral text of the total.
    public let role: StatusRole?

    public init(text: String, role: StatusRole?) {
        self.text = text
        self.role = role
    }
}
