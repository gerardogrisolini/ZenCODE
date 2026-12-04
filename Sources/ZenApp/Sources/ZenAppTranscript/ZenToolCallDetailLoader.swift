//
//  ZenToolCallDetailLoader.swift
//  ZenApp
//
//  Where a row reads the result of a tool call when its detail opens.
//

import Foundation
import SwiftUI
import ZenCODECore

/// Reads the result of one tool call, when the operator opens its detail.
///
/// The rows of a conversation show the metadata of a completed call (its
/// status, its summary, its time) and never its output: what a tool returned
/// is not copied into the projection of a session, and is not kept while the
/// detail stays closed. Opening a row reads that one call from the history the
/// session already holds
/// (`ChatSessionController.toolCallDetail(callID:agentID:)`), and closing it
/// releases what was read.
///
/// A view that shows no loader reads no result: a preview, a test, or a window
/// whose session is gone.
public struct ZenToolCallDetailLoader: Sendable {
    /// The call and, for a call a delegated agent made, that agent; `nil` for
    /// the coordinator's own calls. `nil` as the answer when no history holds
    /// the call.
    private let load: @Sendable (_ callID: String, _ agentID: String?) async -> DirectAgentToolResult?

    public init(load: @escaping @Sendable (_ callID: String, _ agentID: String?) async -> DirectAgentToolResult?) {
        self.load = load
    }

    /// The result of `callID`, read now.
    public func call(_ callID: String, agentID: String? = nil) async -> DirectAgentToolResult? {
        await load(callID, agentID)
    }

    /// This loader as the one of the delegated agent `agentID`: every call is
    /// read as that agent's.
    public func scoped(to agentID: String) -> ZenToolCallDetailLoader {
        let load = load
        return ZenToolCallDetailLoader { callID, _ in
            await load(callID, agentID)
        }
    }
}

private struct ZenToolCallDetailKey: EnvironmentKey {
    static let defaultValue: ZenToolCallDetailLoader? = nil
}

extension EnvironmentValues {
    /// Where a tool call's detail reads its result; `nil` reads none.
    public var zenToolCallDetail: ZenToolCallDetailLoader? {
        get { self[ZenToolCallDetailKey.self] }
        set { self[ZenToolCallDetailKey.self] = newValue }
    }
}
