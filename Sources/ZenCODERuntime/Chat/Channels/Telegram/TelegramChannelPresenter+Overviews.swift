//
//  TelegramChannelPresenter+Overviews.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 30/05/26.
//

import Foundation

extension TelegramChannelPresenter {
    // MARK: - Overviews

    func presentTaskGraphOverview(
        _ overview: ChatTaskGraphOverview?,
        origin: ChatOverviewOrigin,
        publication: ChatOverviewPublication?
    ) async {
        guard let channel, let overview else { return }
        guard origin == .explicit || overview.isSignificant else { return }
        let plainText = TerminalANSIText.stripANSI(
            TerminalTaskGraphLayout.markdown(graph: overview.graph, tasks: overview.tasks, ansiEnabled: false)
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !plainText.isEmpty else { return }
        await channel.enqueueOverview(
            .tasks("📋 Task graph\n\n\(plainText)"),
            taskGraphSignature: overview.signature
        )
    }

    /// Reserves the next publication of the sub-agent overview, before the
    /// controller reads the snapshots: its revision is greater than every
    /// earlier one of the presenter's, and negative, so a reservation the
    /// presenter took is told from the terminal's, whose revisions start
    /// from 1, when a channel switch hands one to the other.
    func reserveSubAgentOverviewPublication() async -> ChatOverviewPublication? {
        lastReservedSubAgentPublicationRevision += 1
        return ChatOverviewPublication(revision: lastReservedSubAgentPublicationRevision)
    }

    /// Whether `revision` is one the presenter reserves: a negative one.
    nonisolated static func isOwnSubAgentPublication(_ revision: Int) -> Bool {
        revision < 0
    }

    /// Whether a publication of the presenter's own reserved with `revision`
    /// was overtaken: a later one of its own went through already.
    private func isOvertaken(_ revision: Int) -> Bool {
        guard let admitted = lastAdmittedSubAgentPublicationRevision else { return false }
        return revision < admitted
    }

    /// Presents the session's sub-agents to the turn in progress: the turn's
    /// `🤖 Sub-agent` status message, created at the first overview the turn
    /// presents and edited in place afterwards, then each partial (💬) and
    /// completed (✅) response not sent yet, as a message of its own.
    ///
    /// A publication of the presenter's own (its `publication` was reserved
    /// by ``reserveSubAgentOverviewPublication()``) that a later one of its
    /// own overtook presents nothing, and marks nothing: the controller
    /// reserves before it reads the snapshots, so a later reservation read
    /// them later, even when its read returned first. It is checked before
    /// the backlog is awaited, and again once it is, since the overtaking
    /// publication may have gone through meanwhile; one that goes through
    /// overtakes the earlier ones even when it sends nothing. A reservation
    /// of another channel (the slot's presenter forwards the reservation and
    /// the presentation to the channel that drives the slot at each moment,
    /// so a switch in between hands one over), or none, is presented as it
    /// comes: it is neither checked nor overtakes anything.
    ///
    /// The drive's backlog is marked as presented first (see
    /// ``channelDidStartDriving()``), so it takes part in the comparison
    /// below. Then nothing is presented, and nothing is remembered, without
    /// a reporter sending the turn or without an agent; an overview whose
    /// ``presentationSignature(signature:tokens:)`` equals the last one
    /// presented sends nothing either.
    func presentSubAgentOverview(
        _ overview: ChatSubAgentOverview,
        origin: ChatOverviewOrigin,
        publication: ChatOverviewPublication?
    ) async {
        let ownRevision = publication.map(\.revision).flatMap {
            Self.isOwnSubAgentPublication($0) ? $0 : nil
        }
        if let ownRevision, isOvertaken(ownRevision) { return }
        guard await markSubAgentBacklogAsPresented(before: overview) else { return }
        if let ownRevision {
            guard !isOvertaken(ownRevision) else { return }
            lastAdmittedSubAgentPublicationRevision = ownRevision
        }
        guard let channel, channel.activeProgressReporter != nil,
              !overview.snapshots.isEmpty else { return }
        let responses = Self.subAgentResponses(of: overview)
        let tokens = responses.map(\.token)
        let signature = Self.presentationSignature(signature: overview.signature, tokens: tokens)
        guard signature != lastPresentedSubAgentOverviewSignature else { return }
        lastPresentedSubAgentOverviewSignature = signature
        let newResponses = rememberSubAgentResponses(tokens)
        if let status = TerminalTelegramTurnActivity.subAgentStatusText(
            rows: TerminalSubAgentOverviewLayout.statusRows(overview.snapshots)
        ) {
            await channel.enqueueOverview(.subAgentStatus(status))
        }
        for response in responses where newResponses.contains(response.token) {
            guard let payload = Self.subAgentResponsePayload(
                heading: response.heading, markdown: response.markdown
            ) else { continue }
            await channel.enqueueOverview(payload)
        }
    }

    /// The identity of what the presenter shows of an overview: its
    /// `signature` and the `tokens` of its responses
    /// (``subAgentResponses(of:)``), which the signature does not carry (a
    /// new response of an agent whose rows did not change is still news).
    nonisolated static func presentationSignature(signature: String, tokens: [String]) -> String {
        ([signature] + tokens).joined(separator: "\u{1D}")
    }

    /// The partial (💬) and completed (✅) responses of `overview`, in the
    /// order the presenter sends them: the partial ones first, then the
    /// completed ones.
    nonisolated static func subAgentResponses(of overview: ChatSubAgentOverview) -> [SubAgentResponse] {
        TerminalSubAgentOverviewLayout.partialResponses(overview.snapshots).map {
            SubAgentResponse(token: $0.token, heading: $0.heading, markdown: $0.markdown)
        } + TerminalSubAgentOverviewLayout.markdownResponses(overview.snapshots).map {
            SubAgentResponse(token: $0.token, heading: $0.heading, markdown: $0.markdown)
        }
    }

    /// Remembers `tokens`, the responses one overview shows, as presented
    /// now, and returns the ones that were not remembered yet: those are
    /// news. The ones already remembered are refreshed first, then the new
    /// ones are added, each pushing out the least recently presented token
    /// past ``maximumRememberedSubAgentResponses``: so a new token never
    /// pushes out a response of the same overview, and a response every
    /// overview keeps showing is never forgotten.
    func rememberSubAgentResponses(_ tokens: [String]) -> Set<String> {
        for token in tokens where rememberedSubAgentResponses[token] != nil {
            subAgentResponseClock &+= 1
            rememberedSubAgentResponses[token] = subAgentResponseClock
        }
        var newTokens = Set<String>()
        for token in tokens where rememberedSubAgentResponses[token] == nil {
            subAgentResponseClock &+= 1
            rememberedSubAgentResponses[token] = subAgentResponseClock
            newTokens.insert(token)
            if rememberedSubAgentResponses.count > Self.maximumRememberedSubAgentResponses,
               let leastRecent = rememberedSubAgentResponses.min(by: { $0.value < $1.value })?.key {
                rememberedSubAgentResponses.removeValue(forKey: leastRecent)
            }
        }
        return newTokens
    }

    /// The payload of a sub-agent response: its heading, without the
    /// terminal's decoration, over its Markdown; `nil` for an empty response.
    nonisolated static func subAgentResponsePayload(
        heading: String,
        markdown: String
    ) -> TerminalTelegramTurnPayload? {
        let heading = TerminalANSIText.stripANSI(heading)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let markdown = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !markdown.isEmpty else {
            return nil
        }
        let text = heading.isEmpty ? markdown : "\(heading)\n\n\(markdown)"
        return .subAgentResponse(text)
    }

    // MARK: - Notices

    /// Starts collecting the notices the session presents, for the remote
    /// command that is about to run. A capture already in progress starts
    /// over.
    func beginNoticeCapture() {
        capturedNotices = []
    }

    /// Stops collecting and returns the text of every session and workflow
    /// notice presented since ``beginNoticeCapture()``, in order, as
    /// ``ChatSessionNoticeText`` words them. Without a capture in progress it
    /// returns no text.
    func endNoticeCapture() -> [String] {
        let notices = capturedNotices ?? []
        capturedNotices = nil
        return notices
    }

    func presentSessionNotice(_ notice: ChatSessionNotice) async {
        let text = ChatSessionNoticeText.text(for: notice)
        if capturedNotices != nil {
            capturedNotices?.append(text)
        } else {
            await channel?.sendSessionText(text)
        }
    }

    func presentWorkflowNotice(_ notice: ChatWorkflowNotice) async {
        let text = ChatSessionNoticeText.text(for: notice)
        if capturedNotices != nil {
            capturedNotices?.append(text)
        } else {
            await channel?.sendSessionText(text)
        }
    }
}
