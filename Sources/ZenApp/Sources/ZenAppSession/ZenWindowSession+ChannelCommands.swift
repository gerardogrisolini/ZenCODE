//
//  ZenWindowSession+ChannelCommands.swift
//  ZenApp
//
//  The channel commands that the window runs through the shared runners of
//  ZenCODECore: `/feature` and `/cron`; and `/tools logs`, through the
//  runtime's opener. Their texts are rows of the window, their notices go to
//  the session's log, and their questions open as the menus and the sheets of
//  the session's requests.
//

import Foundation
import ZenCODECore

extension ZenWindowSession {
    // MARK: - Channel commands

    /// `/feature`, the terminal's, on the controller that runs the line
    /// (``ChannelFeatureCommand``): with the Builder agent only, since the
    /// dispatcher answers the hidden command before it gets here. The
    /// enable/disable menu and the confirmations ask through the session's
    /// requests, which the window shows as popovers and sheets. The result is
    /// the Builder's prompt, when the command built one (`/feature <goal>`
    /// and `/feature edit`).
    func runFeatureCommand(
        _ line: String,
        controller: ChatSessionController
    ) async -> ChannelCommandFollowUp {
        await ChannelFeatureCommand.run(line, controller: controller, output: channelCommandOutputSink())
    }

    /// `/cron`, the terminal's, on the app's ``ChannelCronCommand``
    /// (``ZenAppRuntime/cronCommand``): the prompts scheduled in the user's
    /// crontab, a prompt added in this window's workspace. The report of a
    /// `/cron run` arrives later, as a row of this window while it is open,
    /// and the window stays usable while the job runs.
    func runCronCommand(_ line: String, controller: ChatSessionController) async {
        guard let runtime else { return }
        await runtime.cronCommand.run(line, controller: controller, output: channelCommandOutputSink())
    }

    /// `/tools logs`, which the shared `/tools` leaves to the channel: opens
    /// the system log viewer through the runtime's ``ZenAppRuntime/openSystemLogViewer``
    /// (Console.app in the app) and answers where the tool execution records
    /// are, or why the viewer did not open. Nothing else changes in the
    /// window, and it runs while a prompt is generating.
    func runToolLogsCommand() async {
        guard let runtime else { return }
        guard let openSystemLogViewer = runtime.openSystemLogViewer else {
            await appendLocal(.local(text: Self.noSystemLogViewerText, isFailure: true))
            return
        }
        do {
            try await openSystemLogViewer()
            await appendLocal(.local(text: Self.toolLogsOpenedText, isFailure: false))
        } catch {
            await appendLocal(.local(text: Self.toolLogsFailureText(for: error), isFailure: true))
        }
    }

    /// What a channel command shows goes to this window, while it is open:
    /// a text as a row of the window, notices to the session's log.
    func channelCommandOutputSink() -> ChannelCommandOutputSink {
        { [weak self] output in
            await self?.presentChannelCommandOutput(output)
        }
    }

    private func presentChannelCommandOutput(_ output: ChannelCommandOutput) async {
        guard !isClosed else { return }
        switch output {
        case let .message(text):
            await appendLocal(.local(text: text, isFailure: false))
        case let .failure(text):
            await appendLocal(.local(text: text, isFailure: true))
        case let .notices(notices):
            await ZenWindowSteps.present(notices, in: sessionHost, slotID: slotID)
        }
    }

    /// Puts `prompt`, a prompt a command built for the operator to complete,
    /// in the draft, as the terminal puts it in its input. What the operator
    /// typed meanwhile is kept after it, where the prompt asks for the
    /// requirements.
    func prefillDraft(with prompt: String) {
        guard !isClosed else { return }
        let typed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        draft = typed.isEmpty ? prompt : "\(prompt)\n\(typed)"
    }
}
