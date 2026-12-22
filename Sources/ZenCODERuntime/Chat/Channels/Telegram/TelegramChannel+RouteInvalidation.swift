//
//  TelegramChannel+RouteInvalidation.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation

extension TelegramChannel {
    // MARK: - Route invalidation

    /// A route revoked, rebound, or closed while the turn that came from it
    /// was generating: the turn is stopped, its reporting ends, the route's
    /// pending command replies are torn down, and, when `lease` is the link's
    /// active route, it is forgotten and the shared-chat relay unbound.
    /// Calling it again changes nothing.
    func routeWasInvalidated(_ lease: TerminalTelegramRouteLease) async {
        if activeTurnLease == lease {
            await stopActiveTurn()
        }
        await endTurnReporting()
        commandReplyBindings = commandReplyBindings.filter {
            $0.value.lease != lease
        }
        if activeRouteLease == lease {
            activeRouteLease = nil
            await sharedChatRelayStorage?.deactivate()
            await activeRouteLeaseDidChange(hadLease: true)
        }
    }

    /// Polls the router while the turn on `lease` runs, and reports the
    /// first failed validation. The task holds the channel weakly and ends
    /// once the channel is gone.
    func makeRouteValidationTask(lease: TerminalTelegramRouteLease) -> Task<Void, Never> {
        let router = router
        return Task(name: "ZenCODE.Telegram.route-validation") { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(100)) }
                catch { return }
                guard self != nil else { return }
                guard (try? await router.validate(lease)) != nil else {
                    await self?.reportInvalidatedRoute(lease)
                    return
                }
            }
        }
    }

    /// Handles an invalidated `lease`, unless the turn's validation was
    /// stopped meanwhile. The finishing task is forgotten first, so the
    /// handling can end the turn's reporting without waiting for the task
    /// that is calling it.
    private func reportInvalidatedRoute(_ lease: TerminalTelegramRouteLease) async {
        // Every path that replaces or stops the validation task cancels it
        // synchronously, so a task that is not cancelled is still the
        // current one.
        guard !Task.isCancelled else { return }
        routeValidationTask = nil
        guard activeTurnLease == lease else { return }
        await routeWasInvalidated(lease)
    }

    // MARK: - Presence

    /// Takes the lifecycle-safe typing lease for the turn. Presence is
    /// best-effort: a chat action that fails says nothing about the link or
    /// the turn, so failures are silent. The lease is released by
    /// ``endTurnReporting()`` and fenced by generation, so a renewal that
    /// wakes after teardown exits without touching the wire.
    func beginTurnPresenceIfNeeded() async {
        guard let lease = activeTurnLease,
              await validateLease(lease),
              let chatID = outgoingChatID(for: lease),
              let fence = wireFence(for: lease) else {
            return
        }
        activePresenceLease = await controlService.acquirePresenceLease(
            scope: .turn(
                chatID: chatID,
                topicID: lease.effectiveMessageThreadID
            ),
            fence: fence
        )
    }
}
