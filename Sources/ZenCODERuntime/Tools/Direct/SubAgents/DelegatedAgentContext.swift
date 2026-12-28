//
//  DelegatedAgentContext.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 25/12/26.
//

import Foundation

/// The delegated agent whose turn is running, for the code its tools reach
/// without a parameter that names it, such as the client's text file system.
///
/// The work loop of the agent binds it around the one `sendPrompt` of a turn,
/// replacing the identity of an agent whose message started that turn. It is
/// `nil` in a turn of the root session.
package enum DelegatedAgentContext {
    @TaskLocal package static var agentID: String?
}
