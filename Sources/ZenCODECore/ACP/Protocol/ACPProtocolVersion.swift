//
//  ACPProtocolVersion.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//

import Foundation

/// The ACP protocol versions the bridge speaks. One connection speaks one
/// version: `initialize` selects it, and every later message follows that
/// version's specification.
///
/// The session logic of the bridge is one. It produces ACP v1 shapes, and what
/// v2 writes otherwise is decided at the edges: the updates are translated by
/// ``ACPV2SessionUpdateEncoder`` when ``ACPWriter`` writes them, and the
/// requests have handlers of their own.
enum ACPProtocolVersion: Int, CaseIterable, Sendable {
    case v1 = 1
    case v2 = 2

    /// The range of a `protocolVersion`.
    static let validRequests = 0...65_535

    /// The highest version not above `requested`; `nil` when there is none.
    static func negotiated(requested: Int) -> ACPProtocolVersion? {
        allCases.last { $0.rawValue <= requested }
    }
}
