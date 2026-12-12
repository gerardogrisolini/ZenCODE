//
//  ChatSessionStateStore.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation
import Synchronization

/// Lock-protected session state shared by a ``ChatSessionController`` and the
/// channel that drives it.
///
/// Channels whose command routing runs in another isolation domain (the ACP
/// bridge actor) must check their own fences and update the command state in
/// one synchronous step; the controller fences its writes on the same token.
/// Every read-check-write sequence must therefore run inside one
/// ``withLock(_:)`` call.
package final class ChatSessionStateStore: Sendable {
    package struct State: Sendable {
        package var commandState = ChatCommandState() {
            didSet {
                // A plan without progress forgets the progress last sent; every
                // change of the plan, whoever makes it, passes through here.
                if commandState.activePlan?.hasActiveProgress != true {
                    sentActivePlanProgress = nil
                }
            }
        }
        /// Identifies the running turn; `nil` when no turn may write back.
        package var activeTurnToken: UUID?
        /// The progress last sent to the model (``ChatSessionController/sentActivePlanProgress``).
        var sentActivePlanProgress: String?
    }

    private let state = Mutex(State())

    init() {}

    package func withLock<Result: Sendable>(_ body: (inout State) -> Result) -> Result {
        state.withLock { state in
            body(&state)
        }
    }

    /// A snapshot of the command state. Write it through ``withLock(_:)``.
    var commandState: ChatCommandState {
        withLock { $0.commandState }
    }
}
