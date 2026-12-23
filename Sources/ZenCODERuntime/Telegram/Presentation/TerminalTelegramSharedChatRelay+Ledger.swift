//
//  TerminalTelegramSharedChatRelay+Ledger.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation

extension TerminalTelegramSharedChatRelay {
    // MARK: - Ledger

    /// Installs the receipt of a delivered card, or parks it when the binding is
    /// only suspended.
    ///
    /// Ledger continuity, not the generation, is the authority. The ledger of a
    /// card is still live exactly when the relay's ledger belongs to the same
    /// room and chat *and* was never reset since the card was rendered, which is
    /// true across `/telegram off` → `/telegram on` on that pair and false after
    /// a real room change — including an A→B→A round trip, whose reset makes the
    /// epoch differ even though the pair matches again.
    ///
    /// When the ledger is live but nothing is bound, the send started before
    /// `/telegram off` and answered during it: the card exists in that chat, so
    /// its receipt is kept (bounded) and installed if and only if the same pair
    /// is activated again.
    ///
    /// A card whose sender has no live destination — today the operator's own
    /// traffic, which is relayed as evidence and must never address the Telegram
    /// user back to themselves — gets **no** target at all: not installed, not
    /// parked. Recording one would make the card look answerable to every caller
    /// that only asks "is this a reply to a card?", such as the voice-note guard,
    /// and would divert an ordinary voice prompt into a refusal.
    func recordReceipt(_ receipt: Int, for card: PendingCard) {
        guard card.target.replyDestination != nil else { return }
        let cardContext = Context(
            roomID: card.target.roomID, chatID: card.chatID, lease: card.lease
        )
        guard ledgerContext == cardContext, card.ledgerEpoch == ledgerEpoch else {
            return
        }
        if activeContext == cardContext {
            recordReplyTarget(card.target, receipt: receipt)
        } else if activeContext == nil {
            parkPendingReceipt(card.target, receipt: receipt)
        }
    }

    private func parkPendingReceipt(
        _ target: TerminalTelegramSharedChatReplyTarget,
        receipt: Int
    ) {
        pendingReceipts.append(
            PendingReceipt(ledgerEpoch: ledgerEpoch, receipt: receipt, target: target)
        )
        while pendingReceipts.count > Self.maximumReplyTargets {
            pendingReceipts.removeFirst()
        }
    }

    /// Moves parked receipts of the live ledger into the reply map. The epoch is
    /// re-checked defensively: a reset clears this list, so a surviving entry of
    /// another epoch would be a bug, never a routable target.
    func promotePendingReceipts() {
        guard !pendingReceipts.isEmpty else { return }
        let promotable = pendingReceipts
        pendingReceipts.removeAll()
        for entry in promotable where entry.ledgerEpoch == ledgerEpoch {
            guard entry.target.roomID == activeContext?.roomID,
                  entry.target.chatID == activeContext?.chatID else {
                continue
            }
            recordReplyTarget(entry.target, receipt: entry.receipt)
        }
    }

    func recordReplyTarget(
        _ target: TerminalTelegramSharedChatReplyTarget,
        receipt: Int
    ) {
        if replyTargets.updateValue(target, forKey: receipt) == nil {
            replyTargetOrder.append(receipt)
        }
        while replyTargetOrder.count > Self.maximumReplyTargets {
            let oldest = replyTargetOrder.removeFirst()
            replyTargets.removeValue(forKey: oldest)
        }
    }

    /// Writes "already handled" marks for the messages present in the room, in
    /// transcript order, at the tail of the ledger, without queuing a card.
    ///
    /// The marks fit the bound: they come from the room's transcript, so there
    /// are at most `AgentSharedChat.maximumRetainedMessagesPerRoom` of them,
    /// which ``maximumLedgerEntries`` covers (of a longer list only the newest
    /// `maximumLedgerEntries` are kept). An identity already in the ledger moves
    /// to the tail with the others, so afterwards every message the room still
    /// retains sits behind every entry the room no longer holds. The trim that
    /// follows therefore evicts only identities the transcript has dropped
    /// already, which neither the observer's replay nor a poll can offer again,
    /// and never the mark of a message still present. Queued cards keep their
    /// place in the queue: a card already admitted is still delivered, once.
    func recordPresent(_ messageIDs: [UUID]) {
        var marked = Set<UUID>()
        var ordered: [UUID] = []
        for id in messageIDs.suffix(Self.maximumLedgerEntries) where marked.insert(id).inserted {
            ordered.append(id)
        }
        guard !ordered.isEmpty else { return }
        forwardedOrder.removeAll { marked.contains($0) }
        forwardedOrder.append(contentsOf: ordered)
        forwardedIDs.formUnion(ordered)
        trimLedgerIfNeeded()
    }

    func trimLedgerIfNeeded() {
        while forwardedOrder.count > Self.maximumLedgerEntries {
            let oldest = forwardedOrder.removeFirst()
            forwardedIDs.remove(oldest)
        }
    }

    func resetLedger() {
        ledgerEpoch &+= 1
        forwardedIDs.removeAll()
        forwardedOrder.removeAll()
        replyTargets.removeAll()
        replyTargetOrder.removeAll()
        pendingReceipts.removeAll()
    }
}
