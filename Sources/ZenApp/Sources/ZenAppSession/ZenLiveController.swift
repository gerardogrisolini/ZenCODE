//
//  ZenLiveController.swift
//  ZenApp
//
//  Created by Gerardo Grisolini on 27/12/26.
//
//  Live: the voice session that drives the other sessions of the app. The
//  controller starts it on a host of its own, chooses its model, and stops it.
//

import Foundation
import Observation
import ZenCODECore

/// The Live session of the app, at most one at a time (``ZenAppRuntime/live``).
///
/// It is a session with the Assistant, on a live model, in the user's home
/// folder. In place of the sub-agents it has the `sessions.*` tools, which act
/// on the sessions of the app. Each start composes all it runs on anew
/// (``ZenLiveRuntime``), and each stop releases it: no process, socket, or
/// folder stays. The session is never saved, and neither is the model.
@MainActor
@Observable
public final class ZenLiveController {
    public enum State: Equatable, Sendable { case off, starting, running, stopping }

    public private(set) var state = State.off
    /// The Live session; not `nil` only while it runs.
    public private(set) var session: ZenWindowSession?
    /// Why the last start failed; the next one clears it.
    public private(set) var failure: String?
    /// The open sessions of the window (``ZenWindowSession/id``) that this run
    /// of Live opened or wrote to; empty while Live is off.
    public private(set) var guidedSessionIDs: Set<UUID> = []
    /// The notices of the guided sessions not told to Live yet.
    public internal(set) var heldNoticeCount = 0

    public var isActive: Bool { state != .off }

    /// The model in use, or the one Live would start with.
    public var currentModel: ZenLiveModels.Model? {
        model ?? models.current
    }

    /// `false` while ``chooseModel(_:)`` would do nothing: Live is starting or
    /// stopping, or a line of the session runs, as for `/models`.
    public var canChooseModel: Bool {
        switch state {
        case .off: true
        case .running: session?.isLineRunning == false
        case .starting, .stopping: false
        }
    }

    /// Runs the calls of the `sessions.*` tools, off the main actor; a start
    /// takes the one set at that time.
    @ObservationIgnored var toolHandler: @Sendable (ZenLiveToolCall) async -> ZenLiveToolResult = { call in
        ZenLiveToolResult(text: "\(call.tool.rawValue) is not available in this version of the app.", isError: true)
    }
    /// The owner, set once it is composed.
    @ObservationIgnored weak var runtime: ZenAppRuntime?
    /// What Live is told of the guided sessions.
    @ObservationIgnored let notices = ZenLiveNotices()

    /// The model of the session that starts or runs.
    private var model: ZenLiveModels.Model?
    @ObservationIgnored private let models: ZenLiveModels
    /// What the session that starts or runs is made of.
    @ObservationIgnored private var liveRuntime: ZenLiveRuntime?
    @ObservationIgnored private var startTask: Task<ZenWindowSession?, Never>?
    @ObservationIgnored private var stopTask: Task<Void, Never>?

    init(models: ZenLiveModels) {
        self.models = models
        notices.live = self
    }

    /// Starts Live, or returns the session that runs already. Calls made
    /// during a start wait for it; one made during a stop starts again after
    /// it. `nil` when the start failed (``failure``) or was stopped, and after
    /// the shutdown of the app.
    @discardableResult
    public func start() async -> ZenWindowSession? {
        while let stopTask {
            await stopTask.value
        }
        if let session {
            return session
        }
        if let startTask {
            return await startTask.value
        }
        guard let runtime, !runtime.isShutDown else { return nil }
        failure = nil
        guard let model = models.current else {
            failure = "No live model is available. Add one, with its API key, with zen --setup."
            return nil
        }
        self.model = model
        state = .starting
        let task = Task { await open(model, in: runtime) }
        startTask = task
        return await task.value
    }

    private func open(_ model: ZenLiveModels.Model, in runtime: ZenAppRuntime) async -> ZenWindowSession? {
        var opened: ZenWindowSession?
        do {
            let liveRuntime = try await ZenLiveRuntime.make(modelID: model.id, toolHandler: toolHandler)
            self.liveRuntime = liveRuntime
            try Task.checkCancellation()
            let session = try await ZenWindowSession.openLive(on: liveRuntime, runtime: runtime)
            opened = session
            guard !runtime.isShutDown else { throw CancellationError() }
            try Task.checkCancellation()
            // `/exit`.
            session.closeRequestHandler = { [weak self] _ in
                Task { await self?.stop() }
            }
            startTask = nil
            self.session = session
            state = .running
            // A toggle that ended while the session was opening, or still runs.
            runtime.alignLocalExecAccessMode(of: session)
            runtime.liveSessionDidStart(session)
            return session
        } catch {
            opened?.markClosed()
            await liveRuntime?.close(slotID: opened?.slotID)
            opened?.cancelWork()
            startTask = nil
            // A stop ends what it stopped.
            if state == .starting {
                if !(error is CancellationError) {
                    failure = "Live could not start: \(error.localizedDescription)"
                }
                didEnd()
            }
            return nil
        }
    }

    /// Stops Live, a start in progress too, and returns once everything it ran
    /// on is released. Live voice goes back to the last active session.
    public func stop() async {
        if stopTask == nil, state != .off {
            // Nothing suspends before the session is marked closed.
            let session = session
            session?.markClosed()
            self.session = nil
            guidedSessionIDs = []
            notices.stop()
            runtime?.liveTools.forgetIDs()
            state = .stopping
            startTask?.cancel()
            stopTask = Task { await close(session) }
        }
        await stopTask?.value
    }

    private func close(_ session: ZenWindowSession?) async {
        if let session {
            // `/voice on` waits, in the voice context, for the turn that runs,
            // which ends now anyway: the voice leaves after both.
            session.lineTask?.cancel()
            await runtime?.liveSessionWillEnd(session)
        }
        // Also what a start in progress is made of, so that it ends at once.
        await liveRuntime?.close(slotID: session?.slotID)
        session?.cancelWork()
        _ = await startTask?.value
        stopTask = nil
        didEnd()
    }

    private func didEnd() {
        liveRuntime = nil
        model = nil
        state = .off
    }

    /// Chooses the model of the next start and, while Live runs, moves the
    /// session to it at once, as `/models` does. A move that fails takes the
    /// session and the choice back to the model before. Nothing happens while
    /// ``canChooseModel`` is `false`, or for a model that is not listed.
    public func chooseModel(_ id: ZenLiveModels.Model.ID) {
        guard canChooseModel, let chosen = models.models.first(where: { $0.id == id }) else { return }
        let previousChoice = models.chosenID
        models.choose(id)
        guard let session, let previous = model, previous != chosen else { return }
        // Shown while the session moves.
        model = chosen
        session.applyModel(id: id, previousID: previous.id) { [weak self] session in
            guard let self else { return }
            models.withdraw(id, restoring: previousChoice)
            // A stop, and another start, may have come meanwhile.
            if self.session === session {
                model = previous
            }
        }
    }

    /// Live opened `session` or wrote to it (``guidedSessionIDs``).
    func guide(_ session: ZenWindowSession) {
        guard state == .running, !session.isClosed, !guidedSessionIDs.contains(session.id) else { return }
        guidedSessionIDs.insert(session.id)
        notices.watch(session)
    }

    func sessionDidClose(_ session: ZenWindowSession) {
        guard guidedSessionIDs.contains(session.id) else { return }
        guidedSessionIDs.remove(session.id)
        notices.forget(session)
    }

    /// Stops Live for good: after the shutdown of the app nothing starts.
    func shutdown() async {
        await stop()
    }
}

extension ZenWindowSession {
    /// Moves the session to the model `id`, as the window's line, as a
    /// confirmed `/models` menu does. That creates its runtime session anew:
    /// the voice stops before it and starts again after it, paused if it was.
    /// A move that fails goes back to `previousID` and calls `failed`: the
    /// selection already names the new model when its backend cannot be built.
    fileprivate func applyModel(
        id: String,
        previousID: String,
        failed: @escaping @MainActor (ZenWindowSession) -> Void
    ) {
        startExclusive { [weak self] _ in
            guard let self, let controller = await sessionHost.incarnation(in: slotID)?.controller else { return }
            await voiceHost.sink.perform(.liveModelWillChange(host: voiceHost))
            var notices = await controller.applyModelSelection(id: id).notices
            // A session closed meanwhile fails for that reason alone.
            if !isClosed, notices.contains(where: { $0.channel == .failure }) {
                notices += await controller.applyModelSelection(id: previousID).notices
                failed(self)
            }
            await voiceHost.sink.perform(.liveModelDidChange(host: voiceHost))
            guard !isClosed else { return }
            await ZenWindowSteps.present(notices, in: sessionHost, slotID: slotID)
        }
    }
}
