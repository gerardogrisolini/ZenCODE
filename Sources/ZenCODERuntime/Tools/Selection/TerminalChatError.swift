//
//  TerminalChatError.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 26/05/26.
//

import Foundation

public enum TerminalChatError: LocalizedError {
    case noInputReceived
    case noConfiguredModels
    case modelSelectionRequired
    case interactivePromptUnavailable

    public var errorDescription: String? {
        switch self {
        case .noInputReceived:
            return "No input received on stdin. Run ZenCODE from an interactive terminal, pipe a prompt, or pass --acp for ACP clients."
        case .noConfiguredModels:
            return "No models are configured for ZenCODE. Configure local or remote models in ZenCODE first."
        case .modelSelectionRequired:
            return "No model selected. Run ZenCODE in an interactive terminal and choose one with /models."
        case .interactivePromptUnavailable:
            return "Interactive prompt unavailable: no foreground controlling terminal is available for raw input."
        }
    }
}
