//
//  ZenWindowSession+LiveItems.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 12/12/26.
//

import Foundation
import Observation
import ZenCODECore

extension ZenWindowSession {
    /// The block still streaming as rows, reasoning first: `<liveBlockID>-thought`
    /// and `<liveBlockID>-assistant`, each when it is not empty. Computed from
    /// ``liveThought``, ``liveAssistantText``, ``liveTurnID``, and
    /// ``liveBlockID``.
    public var liveItems: [ZenTranscriptItem] {
        guard let liveBlockID else { return [] }
        var items: [ZenTranscriptItem] = []
        if !liveThought.isEmpty {
            items.append(ZenTranscriptItem(
                id: "\(liveBlockID)-thought",
                turnID: liveTurnID,
                content: .thought(liveThought, isStreaming: true)
            ))
        }
        if !liveAssistantText.isEmpty {
            items.append(ZenTranscriptItem(
                id: "\(liveBlockID)-assistant",
                turnID: liveTurnID,
                content: .assistantText(liveAssistantText, isStreaming: true)
            ))
        }
        return items
    }
}
