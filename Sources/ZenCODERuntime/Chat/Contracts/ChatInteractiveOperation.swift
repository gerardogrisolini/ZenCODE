//
//  ChatInteractiveOperation.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//



/// An operation that needs an interactive host, with the list the terminal
/// prints when it has no interactive terminal.
///
/// The text of each case is the whole non-interactive output of its command,
/// usage line included, except for ``skillUninstall``, whose refusal is a
/// failure message that the `/skills` usage line (``ChatSessionNotice/skillSelectionUsage``)
/// follows as a separate notice.
public enum ChatInteractiveOperation: Sendable, Equatable {
    /// `/models`: the model list, then `Model selection requires an interactive
    /// terminal.` (`ChatSessionController.runModelsCommand(line:)`).
    case modelSelection(models: [AgentSettingsModelManifest], selectedModelID: String?)
    /// `/think`: the thinking levels of `model`, then `Thinking selection
    /// requires an interactive terminal.` (`ChatSessionController.runThinkCommand(line:)`).
    case thinkingSelection(
        model: AgentSettingsModelManifest,
        options: [AgentThinkingSelection],
        selected: AgentThinkingSelection?
    )
    /// `/agents`: the selected agent, the agent list, then the usage line
    /// (`ChatSessionController.runAgentsCommand(line:)`).
    case agentSelection(agents: [AgentProfile], selected: AgentProfile?, manifestPath: String)
    /// `/tools`: the active tools, then the usage line (`handleToolsCommand`).
    case toolSelection(ChatActiveToolsSummary)
    /// `/skills`: the selected skills, then the usage line
    /// (`chooseSkills()`).
    case skillSelection(selected: [PromptSkill])
    /// `/skills uninstall`: `ZenCODE: /skills uninstall requires an interactive
    /// terminal.` on the failure channel (`uninstallSkillsInteractively`).
    case skillUninstall
    /// `/sessions`: the saved sessions, then the usage block
    /// (`ChatSessionController.savedSessionListCommand()`).
    case savedSessionSelection([ChatSavedSessionSummary], activeName: String?)
    /// `/sessions delete`: the saved sessions, then the usage block
    /// (`ChatSessionController.savedSessionDeleteCommand()`).
    case savedSessionDeletion([ChatSavedSessionSummary], activeName: String?)
    /// `/open` without an argument: the files and URLs of the conversation,
    /// then `Selecting an item to open requires an interactive terminal.`
    /// (`runOpenCommand(line:)`).
    case openSelection(candidates: [ChatOpenCandidate])
    /// `/attach` without a path: `ZenCODE: /attach without a path requires an
    /// interactive terminal.`, then the usage block, all on the system channel
    /// (`runAttachCommand(line:)`).
    case attachmentSelection

    public var channel: ChatSessionNoticeChannel {
        switch self {
        case .skillUninstall:
            return .failure
        case .modelSelection,
             .thinkingSelection,
             .agentSelection,
             .toolSelection,
             .skillSelection,
             .savedSessionSelection,
             .savedSessionDeletion,
             .openSelection,
             .attachmentSelection:
            return .system
        }
    }
}

/// The DS4 KV checkpoint outcomes of saving and loading a session.
public enum ChatEngineCheckpointNotice: Sendable, Equatable {
    /// The checkpoint was written next to the saved session.
    case saved
    /// Nothing was written: the session holds images.
    case skippedImages
    /// Nothing was written: the engine holds no live state for the session.
    case skippedNoLiveState
    /// Writing the checkpoint failed; the saved session stays valid. Failure
    /// channel.
    case saveFailed(description: String)
    /// A progress status the backend reported while restoring.
    case status(String)
    /// The checkpoint was loaded.
    case restored
    /// The checkpoint does not match the open model; the prompt is evaluated
    /// again.
    case incompatible
    /// Loading the checkpoint failed; the session still loads. Failure channel.
    case restoreFailed(reason: String)

    public var channel: ChatSessionNoticeChannel {
        switch self {
        case .saveFailed, .restoreFailed:
            return .failure
        case .saved, .skippedImages, .skippedNoLiveState, .status, .restored, .incompatible:
            return .system
        }
    }
}
