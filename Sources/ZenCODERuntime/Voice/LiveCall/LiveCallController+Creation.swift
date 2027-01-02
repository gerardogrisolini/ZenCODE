//
//  LiveCallController+Creation.swift
//  ZenCODE
//
//  Created by Gerardo Grisolini on 02/01/27.
//
//  The live call of a chat session: the feature that serves its media, what it
//  reads of the session, and what it is told of it.
//

import Foundation

extension LiveCallController {
    /// The kind of service a feature offers to carry the media of a call.
    static let serviceKind = "live.call"

    /// Hands what the user asks for in a call to its session (see
    /// ``Services/submitRequest``).
    typealias RequestSubmission = @Sendable (ChatSpokenRequest) async -> ChatSpokenRequestOutcome

    /// The live call about `session`, or what to install when no active feature
    /// can carry one. The session is not retained.
    static func creation(
        session: ChatSessionController,
        submitRequest: @escaping RequestSubmission,
        callbacks: VoiceModeCallbacks
    ) -> VoiceModeControllerCreation {
        creation(
            session: session,
            bundles: SwiftFeatureRuntime.defaultFeatureBundles(),
            submitRequest: submitRequest,
            callbacks: callbacks
        )
    }

    /// `bundles` are the features that are installed and enabled. Of those that
    /// offer the service, the first by ID serves the call.
    static func creation(
        session: ChatSessionController,
        bundles: [SwiftFeatureBundle],
        submitRequest: @escaping RequestSubmission,
        callbacks: VoiceModeCallbacks
    ) -> VoiceModeControllerCreation {
        guard let provider = SwiftBundledFeatureCatalog
            .serviceProviders(ofKind: serviceKind, in: bundles)
            .min(by: { $0.featureID < $1.featureID }),
            let feature = bundles.first(where: { $0.id == provider.featureID }) else {
            return .unavailable(unavailableMessage)
        }
        let workspace = session.workingDirectory
        return .ready(LiveCallController(
            services: Services(
                media: LiveCallFeatureMedia(
                    executableURL: feature.executableURL,
                    toolName: provider.service.tool
                ),
                calls: LiveCallSignaling(workspaceRootURL: workspace),
                makeChannel: { LiveCallSideband(call: $0) },
                readSession: { [weak session] in
                    guard let session else {
                        return nil
                    }
                    return await reading(of: session)
                },
                submitRequest: submitRequest,
                observeSession: { [weak session] report in
                    let observer = LiveCallSessionObserver(report: report)
                    if let session {
                        await observer.start(on: session)
                    }
                    await observer.stopWhenCancelled()
                }
            ),
            instructions: instructions(
                projectName: workspace.lastPathComponent,
                language: ResponseLanguageResolver.lockedDisplayName()
            ),
            callbacks: callbacks
        ))
    }

    /// The features of the catalog that could carry a call here are named, to
    /// say what to install.
    private static var unavailableMessage: String {
        let names = SwiftBundledFeatureCatalog
            .catalogServiceProviders(ofKind: serviceKind)
            .map { SwiftFeatureRuntime.adoptedDisplayName(for: $0.featureID) }
        let suggestion = names.isEmpty ? "one that can" : "the \(names.joined(separator: " or ")) feature"
        return "ZenCODE: no installed and enabled feature can make live calls. "
            + "Install or enable \(suggestion) with `zen --setup`.\n"
    }

    /// What a call reads of `session`; `nil` once another one took its place in
    /// the slot of its host, or the host is gone.
    @ChatSessionActor
    static func reading(of session: ChatSessionController) async -> LiveCallSessionReading? {
        var isDrivenByTelegram = false
        if let binding = session.hostBinding {
            guard let host = binding.host,
                  host.incarnation(in: binding.slotID)?.controller === session else {
                return nil
            }
            isDrivenByTelegram = host.activeChannel(in: binding.slotID) == .telegram
        }
        return LiveCallSessionReading(
            transcript: session.transcript,
            screen: await session.managementRuntime?.sharedScreen(sessionID: session.sessionID),
            isDrivenByTelegram: isDrivenByTelegram
        )
    }
}
