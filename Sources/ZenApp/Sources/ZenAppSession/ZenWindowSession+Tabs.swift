//
//  ZenWindowSession+Tabs.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//
//  The tabs of a window: the conversation and the transcript of each
//  sub-agent the operator opened.
//

import Foundation
import ZenCODECore

extension ZenWindowSession {
    // MARK: - Tabs

    /// The model of the open tab of the sub-agent `agentID`; `nil` when no
    /// such tab is open.
    public func subAgentTab(_ agentID: String) -> ZenSubAgentTranscriptModel? {
        subAgentTabs.first { $0.agentID == agentID }
    }

    /// Opens the tab of the sub-agent `agentID` of the current session, after
    /// the open ones, unless it is open already, and selects it. The tab
    /// starts with the agent's snapshot from the latest overview and follows
    /// the agent from then on, selected before it starts.
    public func openSubAgentTab(_ agentID: String) {
        guard !isClosed else { return }
        guard subAgentTab(agentID) == nil else {
            selectTab(.subAgent(agentID))
            return
        }
        let voiceHost = voiceHost
        let model = ZenSubAgentTranscriptModel(
            agentID: agentID,
            snapshot: subAgents.snapshots.first { $0.id == agentID },
            source: .incarnation(epoch: current.epoch, agentID: agentID, in: sessionHost, slotID: slotID),
            readAloud: { text in
                // Read only while this tab is the selected one of the active
                // window (``ZenAppVoice``).
                voiceHost.post(.readSubAgentAnswer(text, agentID: agentID, host: voiceHost))
            }
        )
        subAgentTabs.append(model)
        selectTab(.subAgent(agentID))
        model.start()
    }

    /// Closes the tab of the sub-agent `agentID` and stops its model. When it
    /// was selected, the tab after it is selected, else the one before it
    /// (``ZenWindowTab/selection(afterClosing:in:selected:)``).
    public func closeSubAgentTab(_ agentID: String) {
        guard let index = subAgentTabs.firstIndex(where: { $0.agentID == agentID }) else { return }
        let selection = ZenWindowTab.selection(afterClosing: agentID, in: tabs, selected: selectedTab)
        subAgentTabs[index].stop()
        subAgentTabs.remove(at: index)
        setSelectedTab(selection)
    }

    /// Selects `tab`, when it is ``ZenWindowTab/chat`` or an open sub-agent
    /// tab.
    public func selectTab(_ tab: ZenWindowTab) {
        guard tabs.contains(tab) else { return }
        setSelectedTab(tab)
    }

    /// Selects `tab` and tells every sub-agent model whether its tab is the
    /// selected one (``ZenSubAgentTranscriptModel/select(_:isTextToSpeech:)``),
    /// and whether `/voice on` reads aloud. The answers read aloud follow the
    /// selected tab (``ZenVoiceRequest/readingSourceChanged(agentID:host:)``).
    private func setSelectedTab(_ tab: ZenWindowTab) {
        if selectedTab != tab {
            selectedTab = tab
            let agentID: String? = if case let .subAgent(id) = tab { id } else { nil }
            voiceHost.post(.readingSourceChanged(agentID: agentID, host: voiceHost))
        }
        let isTextToSpeech = voiceState.isTextToSpeech
        for model in subAgentTabs {
            model.select(tab == .subAgent(model.agentID), isTextToSpeech: isTextToSpeech)
        }
    }

    /// Closes every sub-agent tab, stopping their models, and selects the
    /// conversation.
    func closeSubAgentTabs() {
        stopSubAgentTabs()
        if !subAgentTabs.isEmpty {
            subAgentTabs = []
        }
        setSelectedTab(.chat)
    }

    func stopSubAgentTabs() {
        for model in subAgentTabs {
            model.stop()
        }
    }
}
