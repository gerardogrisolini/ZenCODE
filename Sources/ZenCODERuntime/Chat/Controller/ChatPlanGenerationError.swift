//
//  ChatPlanGenerationError.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation

/// Why a `/plan` turn could not record the Planner's output.
public enum ChatPlanGenerationError: LocalizedError {
    case plannerOutputUnavailable
    case sessionHistoryUnavailable

    public var errorDescription: String? {
        switch self {
        case .plannerOutputUnavailable:
            return "The Planner returned no output for this /plan turn; only the Planner's own output is "
                + "used as the plan. Run /plan <goal> again."
        case .sessionHistoryUnavailable:
            return "The Planner produced a plan, but ZenCODE could not replace the current "
                + "agent's response in the session history. The plan was not recorded."
        }
    }
}
