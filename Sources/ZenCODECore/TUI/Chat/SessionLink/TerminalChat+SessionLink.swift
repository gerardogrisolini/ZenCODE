//
//  TerminalChat+SessionLink.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 29/12/26.
//
//  What the terminal shows of the session that opened this one
//  (``TerminalSessionLink``).
//

import Foundation
import ZenCODERuntime

extension TerminalChat {
    /// Links the session to the one that opened it, when `--session-link` names
    /// its invitation.
    func connectSessionLinkIfNeeded() async {
        guard let path = configuration.sessionLinkPath else { return }
        let link = TerminalSessionLink(chat: self)
        sessionLink = link
        await link.connect(to: path)
    }

    /// Writes `prompt`, which is about to run, marked when the user did not type
    /// it.
    func writeSubmittedPrompt(_ prompt: String, from origin: TerminalPromptOrigin) async {
        switch origin {
        // The prompt of a notice is hidden, and never gets here.
        case .local, .notice:
            await writeSubmittedPrompt(prompt)
        case .link:
            await renderCoordinator.writeSubmittedPrompt(
                SharedChatMentionParser.terminalSafeText(prompt),
                heading: "From the other session:"
            )
        case .live:
            await renderCoordinator.writeSubmittedPrompt(
                SharedChatMentionParser.terminalSafeText(prompt),
                heading: "By voice:"
            )
        }
    }

    /// ``deliverSharedChatMention(_:messageID:)`` for the session that opened this
    /// one, which is told of what follows.
    func deliverSharedChatMentionFromLink(_ route: SharedChatMentionRoute) async -> String? {
        let messageID = UUID()
        sessionLink?.news?.controllerWrites(messageID)
        return await deliverSharedChatMention(route, messageID: messageID)
    }

    /// Writes the name of the slash command another session sent, `line`: what
    /// the command shows, its whole line if any, follows as for one of the user.
    func writeLinkedCommand(_ line: String) async {
        await writeSystemMessage("From the other session: \(Self.commandToken(from: line) ?? line)\n")
    }
}
