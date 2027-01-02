//
//  TerminalInteractivePanelLoop+SpokenRequests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 03/01/27.
//
//  The requests by voice of a `/live` call in the queue of the panel loop that
//  do not run.
//

import Foundation
import ZenCODERuntime

extension TerminalInteractivePanelLoop {
    /// Says in the chat that `request` does not run, and tells the call that made
    /// it.
    func refuse(_ request: ChatSpokenRequest, reason: String) async {
        await chat.writeSessionNotice(
            .operationFailed(description: "a request by voice was not done: \(reason)")
        )
        await chat.chatSession.spokenRequestWasRefused(request, reason: reason)
    }

    /// The line of the prompt of `origin` ran. Of a request by voice, a turn
    /// that started tells its own end (``startGeneration(attempt:)``), and one
    /// that could not be reserved waits again; any other one ends here, and the
    /// session hears of it.
    func spokenLineDidEnd(_ origin: TerminalPromptOrigin) async {
        guard let request = origin.spokenRequest,
              !isGenerating, !queuedPrompts.origins.contains(origin) else {
            return
        }
        await chat.chatSession.spokenRequestLineDidEnd(request)
    }

    /// Empties the queue of a chat that ends. A request by voice does not vanish
    /// with it in silence, as nothing else remembers it.
    func dropQueuedPrompts() async {
        var requests: [ChatSpokenRequest] = []
        while let prompt = queuedPrompts.dequeue() {
            if let request = prompt.origin.spokenRequest {
                requests.append(request)
            }
        }
        for request in requests {
            await refuse(request, reason: TerminalVoiceModeHost.closingChatReason)
        }
    }
}
