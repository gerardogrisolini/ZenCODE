//
//  AgentToolPreapprovalCheck.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 01/01/27.
//

import Synchronization

/// The question whether a request is already approved, which nobody is to be
/// asked about.
///
/// The executor of `local.exec` sets it in
/// ``AgentToolAuthorizationContext/preapprovalCheck`` around a call of its
/// ``AgentToolAuthorizationHandler``, because a command that is not approved runs
/// in a sandbox instead of waiting for the operator. Who remembers the decisions
/// of the operator, as ``ChatToolConsentAuthorizer`` does, answers it with
/// ``answer(isApproved:)`` and returns at once, without showing anything.
///
/// A handler that knows nothing of it stays correct: it decides as for every
/// request, and its decision holds. An approval runs the command outside the
/// sandbox, and a refusal runs nothing.
public final class AgentToolPreapprovalCheck: Sendable {
    private let givenAnswer = Mutex<Bool?>(nil)

    public init() {}

    /// Whether the request is already approved, or `nil` as long as nobody
    /// answered.
    public var isApproved: Bool? {
        givenAnswer.withLock { $0 }
    }

    /// Says whether an earlier decision of the operator approves the request. Of
    /// several answers one that denies it holds.
    public func answer(isApproved: Bool) {
        givenAnswer.withLock { $0 = isApproved && $0 != false }
    }
}
