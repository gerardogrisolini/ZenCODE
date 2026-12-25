//
//  ChatSessionHostPromptWaitTests.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 24/12/26.
//

import Foundation
import Testing
@testable import ZenCODERuntime

/// `ChatSessionHost.reservePromptWhenAvailable(in:)`: a prompt that waits for a
/// busy slot gets it as soon as it is free, or learns why it never will.
@ChatSessionActor
@Suite(.timeLimit(.minutes(1)))
struct ChatSessionHostPromptWaitTests {
    private struct SilentPresenter: ChatSessionPresenter {}

    private let host: ChatSessionHost
    private let slotID: ChatSlotID

    init() async throws {
        let configuration = try AgentConfiguration(
            hostedModelID: "test-model",
            availableModels: [
                AgentSettingsModelManifest(id: "test-model", kind: .remoteAPI, modelID: "local/test-model"),
            ],
            runMode: .acp,
            workingDirectory: FileManager.default.temporaryDirectory
        )
        let runner = AgentCoreSessionRunner()
        host = ChatSessionHost(runner: runner, environment: ChatSessionEnvironment(
            configuration: configuration,
            featureRuntime: runner.swiftFeatureRuntime,
            userHomeDirectoryURL: FileManager.default.temporaryDirectory
        ))
        slotID = try host.openSlot(ChatSlotDescriptor(
            identity: .acpSession("session"),
            workingDirectory: FileManager.default.temporaryDirectory,
            presenter: SilentPresenter(),
            interaction: .host(RefusingHost()),
            authorizer: ChatToolConsentAuthorizer(host: RefusingHost())
        ), sessionID: "session").slotID
    }

    /// Starts a wait and returns once it is registered.
    private func startWaiting() async -> Task<ChatPromptReservation, any Error> {
        let task = Task.immediate { try await host.reservePromptWhenAvailable(in: slotID) }
        #expect(host.retirement.hasPromptWaiter(in: slotID))
        return task
    }

    private func hostError(of task: Task<ChatPromptReservation, any Error>) async -> ChatSessionHostError? {
        await #expect(throws: ChatSessionHostError.self) { try await task.value }
    }

    @Test
    func aFreeSlotIsReservedAtOnce() async throws {
        let reservation = try await host.reservePromptWhenAvailable(in: slotID)
        #expect(host.holdsPrompt(reservation))
    }

    @Test
    func theSlotGoesToTheFirstThatWaitsInTheStepThatFreesIt() async throws {
        let running = try host.reservePrompt(in: slotID)
        let first = await startWaiting()
        let second = await startWaiting()

        host.releasePrompt(running)
        #expect(throws: ChatSessionHostError.sessionBusy) { try host.reservePrompt(in: slotID) }
        let firstReservation = try await first.value
        #expect(host.holdsPrompt(firstReservation))
        // A cancellation frees the slot as a release does.
        host.cancelPrompt(in: slotID)
        #expect(host.holdsPrompt(try await second.value))
    }

    @Test
    func theEndOfAReconfigurationServesTheWait() async throws {
        let reconfiguration = try host.reserveReconfiguration(in: slotID)
        let waiting = await startWaiting()
        host.releaseReconfiguration(reconfiguration)
        #expect(host.holdsPrompt(try await waiting.value))
    }

    @Test
    func aCancelledWaitLeavesNothingReserved() async throws {
        let running = try host.reservePrompt(in: slotID)
        let cancelled = await startWaiting()
        let next = await startWaiting()
        cancelled.cancel()
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        host.releasePrompt(running)
        #expect(host.holdsPrompt(try await next.value))
    }

    /// The slot was handed over and the wait cancelled before it resumed.
    @Test
    func aWaitCancelledAsItIsServedGivesTheSlotBack() async throws {
        let running = try host.reservePrompt(in: slotID)
        let cancelled = await startWaiting()
        host.releasePrompt(running)
        cancelled.cancel()
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        #expect(try host.holdsPrompt(host.reservePrompt(in: slotID)))
    }

    @Test
    func theEndOfTheSlotEndsTheWait() async throws {
        let incarnation = try #require(host.slots[slotID]?.incarnation)
        _ = try host.reservePrompt(in: slotID)

        let retired = await startWaiting()
        host.retireIncarnation(in: slotID, controller: incarnation.controller)
        #expect(await hostError(of: retired) == .noSession)
        await #expect(throws: ChatSessionHostError.noSession) {
            try await host.reservePromptWhenAvailable(in: slotID)
        }
        await host.closeSlot(slotID)
        await #expect(throws: ChatSessionHostError.unknownSlot) {
            try await host.reservePromptWhenAvailable(in: slotID)
        }
    }

    @Test
    func theEndOfTheSessionEndsTheWait() async throws {
        _ = try host.reservePrompt(in: slotID)
        let waiting = await startWaiting()
        await host.closeSession(in: slotID)
        #expect(await hostError(of: waiting) == .noSession)
    }

    @Test
    func theShutdownEndsTheWait() async throws {
        _ = try host.reservePrompt(in: slotID)
        let waiting = await startWaiting()
        host.beginShutdown()
        #expect(await hostError(of: waiting) == .shutDown)
    }
}

private struct RefusingHost: ChatInteractionHost {
    var capabilities: ChatChannelCapabilities { [] }

    func requestToolConsent(_ request: AgentToolAuthorizationRequest) async -> ChatConsentDecision? { nil }
}
